package record

import "core:fmt"
import "core:testing"

import "rdf:rdf"

// mem_fs_clone's tests: a store written over a Mem_FS, the Mem_FS
// cloned with that store still open and idle, and a store opened over
// the clone reading what the store over the source reads — the same
// files byte for byte at the same slots, the same epoch, the same term
// ids, the same facts. Then the two diverge, and neither sees the
// other's writes. The source carries a removed file's blank slot in
// the middle of its list, made the way a store makes one — recovery
// removing a rotation-crash husk — so the slot a later segment takes,
// and the handle a resumed writer holds, are the slots of the source.

@(private = "file")
TARGET :: 200 // bytes per segment: a few epochs each, so the log rotates

@(private = "file")
mf_open :: proc(t: ^testing.T, s: ^Store, fs: ^Mem_FS, loc := #caller_location) -> (tear: Tear, ok: bool) {
	err: Open_Error
	lerr: Load_Error
	werr: Writer_Error
	tear, err, lerr, werr = store_open(s, "store", mem_file_ops(fs), target_size = TARGET)
	testing.expect_value(t, err, Open_Error.None, loc = loc)
	testing.expect_value(t, lerr, Load_Error.None, loc = loc)
	testing.expect_value(t, werr, Writer_Error.None, loc = loc)
	return tear, err == .None && lerr == .None && werr == .None
}

@(private = "file")
mf_assert :: proc(t: ^testing.T, s: ^Store, subject: string, loc := #caller_location) -> Epoch {
	ops := [1]Op{{kind = .Assert, quad = {triple = {rdf.IRI(subject), rdf.IRI("http://ex/p"), rdf.IRI("http://ex/o")}}}}
	e, _, err := apply(s, {ops = ops[:]})
	testing.expect_value(t, err, Apply_Error{}, loc = loc)
	return e
}

// mf_id is the subject's term id in the store's latest snapshot, 0 if
// it is not a term there.
@(private = "file")
mf_id :: proc(s: ^Store, subject: string) -> Term_ID {
	snap, err := store_latest(s)
	if err != .None {
		return 0
	}
	defer snapshot_release(&snap)
	id, _ := snapshot_resolve(snap, rdf.IRI(subject))
	return id
}

@(private = "file")
mf_has :: proc(s: ^Store, subject: string) -> bool {
	snap, err := store_latest(s)
	if err != .None {
		return false
	}
	defer snapshot_release(&snap)
	p: Pattern
	ok: bool
	if p.s, ok = snapshot_resolve(snap, rdf.IRI(subject)); !ok {
		return false
	}
	if p.p, ok = snapshot_resolve(snap, rdf.IRI("http://ex/p")); !ok {
		return false
	}
	if p.o, ok = snapshot_resolve(snap, rdf.IRI("http://ex/o")); !ok {
		return false
	}
	p.g = MATCH_DEFAULT_GRAPH
	return snapshot_exists(snap, p, {origin = .Any, scope = .All})
}

@(private = "file")
mf_epoch :: proc(s: ^Store) -> Epoch {
	snap, err := store_latest(s)
	if err != .None {
		return 0
	}
	defer snapshot_release(&snap)
	return snap.epoch
}

// mf_same reports whether the two filesystems hold the same files at
// the same slots, byte for byte.
@(private = "file")
mf_same :: proc(a, b: ^Mem_FS) -> bool {
	if len(a.files) != len(b.files) {
		return false
	}
	for f, i in a.files {
		g := b.files[i]
		if f.name != g.name || string(f.data[:]) != string(g.data[:]) {
			return false
		}
	}
	return true
}

@(private = "file")
mf_segments :: proc(fs: ^Mem_FS) -> (n: u32) {
	buf: [64]byte
	for {
		if mf_find(fs, segment_path(buf[:], "store", n + 1)) < 0 {
			return n
		}
		n += 1
	}
}

@(private = "file")
mf_find :: proc(fs: ^Mem_FS, path: string) -> int {
	for f, i in fs.files {
		if f.name == path {
			return i
		}
	}
	return -1
}

@(test)
test_mem_fs_clone_store :: proc(t: ^testing.T) {
	src: Mem_FS
	defer mem_fs_destroy(&src)

	// First life: enough epochs to rotate, then a rotation-crash husk
	// left past the last segment — a file shorter than a header.
	name: [32]byte
	{
		s: Store
		if _, ok := mf_open(t, &s, &src); !ok {
			return
		}
		for i in 0 ..< 6 {
			mf_assert(t, &s, fmt.bprintf(name[:], "http://ex/s%d", i))
		}
		store_close(&s)
	}
	segments := mf_segments(&src)
	testing.expect(t, segments >= 2, "the first life rotated")
	path_buf: [64]byte
	husk := segment_path(path_buf[:], "store", segments + 1)
	ops := mem_file_ops(&src)
	h, cok := ops.create(ops.data, husk)
	testing.expect(t, cok, "the husk is created")
	testing.expect(t, ops.append(ops.data, h, transmute([]byte)string("RDFLOG")), "the husk has a few bytes")
	husk_slot := int(h) - 1

	// Second life: recovery removes the husk, leaving its slot blank in
	// the middle of the list once the next rotation takes a new one.
	s: Store
	tear, ok := mf_open(t, &s, &src)
	if !ok {
		return
	}
	defer store_close(&s)
	testing.expect_value(t, tear.kind, Tear_Kind.Header)
	testing.expect_value(t, tear.segment, segments + 1)
	for i in 6 ..< 12 {
		mf_assert(t, &s, fmt.bprintf(name[:], "http://ex/s%d", i))
	}
	testing.expect(t, mf_segments(&src) > segments, "the second life rotated")
	testing.expect_value(t, src.files[husk_slot].name, "")
	testing.expect_value(t, len(src.files[husk_slot].data), 0)
	testing.expect(t, husk_slot < len(src.files) - 1, "the blank slot is not the last")

	// The clone, taken with the store over the source open and idle.
	dst := mem_fs_clone(&src)
	defer mem_fs_destroy(&dst)
	testing.expect(t, mf_same(&src, &dst), "the clone holds the same files at the same slots, byte for byte")
	testing.expect_value(t, dst.files[husk_slot].name, "")
	testing.expect_value(t, len(dst.files[husk_slot].data), 0)
	testing.expect(t, raw_data(dst.files) != raw_data(src.files), "the clone has its own list")
	for f, i in dst.files {
		if len(f.data) > 0 {
			testing.expectf(t, raw_data(f.data) != raw_data(src.files[i].data), "slot %d has its own bytes", i)
		}
	}

	// A store over the clone reads what the store over the source reads,
	// and its resumed writer holds the source writer's slot.
	c: Store
	if _, cok2 := mf_open(t, &c, &dst); !cok2 {
		return
	}
	defer store_close(&c)
	testing.expect_value(t, mf_epoch(&c), mf_epoch(&s))
	testing.expect_value(t, c.writer.seg, s.writer.seg)
	testing.expect_value(t, c.writer.seg_no, s.writer.seg_no)
	for i in 0 ..< 12 {
		subj := fmt.bprintf(name[:], "http://ex/s%d", i)
		testing.expectf(t, mf_has(&c, subj), "the clone's store has %s", subj)
		testing.expect_value(t, mf_id(&c, subj), mf_id(&s, subj))
	}
	testing.expect_value(t, mf_id(&c, "http://ex/p"), mf_id(&s, "http://ex/p"))

	// Then they diverge, each unseen by the other.
	es := mf_assert(t, &s, "http://ex/only-source")
	ec := mf_assert(t, &c, "http://ex/only-clone")
	testing.expect_value(t, ec, es) // the same next epoch on both
	testing.expect(t, mf_has(&s, "http://ex/only-source"), "the source's store has its own write")
	testing.expect(t, !mf_has(&s, "http://ex/only-clone"), "the source's store does not see the clone's write")
	testing.expect(t, mf_has(&c, "http://ex/only-clone"), "the clone's store has its own write")
	testing.expect(t, !mf_has(&c, "http://ex/only-source"), "the clone's store does not see the source's write")
	testing.expect(t, !mf_same(&src, &dst), "the files diverged")
	testing.expect_value(t, dst.files[husk_slot].name, "")
	testing.expect_value(t, src.files[husk_slot].name, "")
}

// The divergence survives a reboot: each Mem_FS replays only its own
// writes, which is the bytes being independent and not only the
// resident stores.
@(test)
test_mem_fs_clone_reopen :: proc(t: ^testing.T) {
	src: Mem_FS
	defer mem_fs_destroy(&src)
	name: [32]byte
	{
		s: Store
		if _, ok := mf_open(t, &s, &src); !ok {
			return
		}
		for i in 0 ..< 4 {
			mf_assert(t, &s, fmt.bprintf(name[:], "http://ex/s%d", i))
		}
		store_close(&s)
	}

	dst := mem_fs_clone(&src)
	defer mem_fs_destroy(&dst)

	write :: proc(t: ^testing.T, fs: ^Mem_FS, subject: string) {
		s: Store
		if _, ok := mf_open(t, &s, fs); !ok {
			return
		}
		mf_assert(t, &s, subject)
		store_close(&s)
	}
	write(t, &src, "http://ex/only-source")
	write(t, &dst, "http://ex/only-clone")

	s, c: Store
	if _, ok := mf_open(t, &s, &src); !ok {
		return
	}
	defer store_close(&s)
	if _, ok := mf_open(t, &c, &dst); !ok {
		return
	}
	defer store_close(&c)
	testing.expect_value(t, mf_epoch(&c), mf_epoch(&s))
	testing.expect(t, mf_has(&s, "http://ex/only-source") && !mf_has(&s, "http://ex/only-clone"), "the source replays its own write only")
	testing.expect(t, mf_has(&c, "http://ex/only-clone") && !mf_has(&c, "http://ex/only-source"), "the clone replays its own write only")
	for i in 0 ..< 4 {
		subj := fmt.bprintf(name[:], "http://ex/s%d", i)
		testing.expect_value(t, mf_id(&c, subj), mf_id(&s, subj))
	}
}

// The zero value clones to an empty filesystem, and a clone of a
// clone is still byte for byte the original.
@(test)
test_mem_fs_clone_empty :: proc(t: ^testing.T) {
	zero: Mem_FS
	empty := mem_fs_clone(&zero)
	defer mem_fs_destroy(&empty)
	testing.expect_value(t, len(empty.files), 0)

	src: Mem_FS
	defer mem_fs_destroy(&src)
	ops := mem_file_ops(&src)
	_, aok := ops.create(ops.data, "a")
	_, bok := ops.create(ops.data, "b") // left empty
	testing.expect(t, aok && bok, "both files are created")
	testing.expect(t, ops.put_file(ops.data, "a", transmute([]byte)string("bytes")), "a has bytes")
	testing.expect(t, ops.remove(ops.data, "a"), "a is removed")
	_, cok := ops.create(ops.data, "c")
	testing.expect(t, cok, "c is created")

	one := mem_fs_clone(&src)
	defer mem_fs_destroy(&one)
	two := mem_fs_clone(&one)
	defer mem_fs_destroy(&two)
	testing.expect(t, mf_same(&src, &two), "a clone of a clone is the original")
	testing.expect_value(t, len(two.files), 3)
	testing.expect_value(t, two.files[0].name, "")
	two_ops := mem_file_ops(&two)
	hb, ob := two_ops.open_append(two_ops.data, "b")
	hc, oc := two_ops.open_append(two_ops.data, "c")
	testing.expect(t, ob && oc, "b and c open in the clone")
	testing.expect_value(t, hb, File_Handle(2))
	testing.expect_value(t, hc, File_Handle(3))
	_, oa := two_ops.open_append(two_ops.data, "a")
	testing.expect(t, !oa, "a is gone from the clone too")
}
