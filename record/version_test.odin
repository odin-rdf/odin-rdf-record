package record

import "core:fmt"
import "core:strings"
import "core:testing"

import "rdf:rdf"

// A store of another log format version is not a damaged store, and
// every public reader that decodes a segment header says which it is
// (log.md par. 3, "Another version is not damage"). The store here is
// written the way an application writes one — store_open and apply,
// rotating under a small target so it has several segments — and then
// has its headers re-encoded at another version with the CRC made
// good, so the framing, the records and the chain are all sound and
// only the version differs. Each of verify, log_read and store_open
// must answer .Version_Mismatch with the version found and the segment
// carrying it, change nothing, and open nothing; the same bytes with
// the version field damaged and the CRC left stale must still be
// .Bad_Header. The CLI's half is test_tool_version, and the
// independent verifier's is the proof corpus.

@(private = "file")
VSTORE :: "store"

@(private = "file")
VASSERTS :: 6

// version_store writes VASSERTS single-assert epochs through the
// application's path and returns how many segments they took.
@(private = "file")
version_store :: proc(t: ^testing.T, fs: ^Mem_FS) -> (segments: u32) {
	s: Store
	_, err, lerr, werr := store_open(&s, VSTORE, mem_file_ops(fs), target_size = 200)
	testing.expect_value(t, err, Open_Error.None)
	testing.expect_value(t, lerr, Load_Error.None)
	testing.expect_value(t, werr, Writer_Error.None)
	if err != .None || lerr != .None || werr != .None {
		return 0
	}
	name: [32]byte
	for i in 0 ..< VASSERTS {
		subj := fmt.bprintf(name[:], "http://ex/s%d", i)
		ops := [1]Op{{kind = .Assert, quad = {triple = {rdf.IRI(subj), rdf.IRI("http://ex/p"), rdf.IRI("http://ex/o")}}}}
		_, _, aerr := apply(&s, {ops = ops[:]})
		testing.expect_value(t, aerr, Apply_Error{})
	}
	store_close(&s)
	for f in fs.files {
		if strings.has_suffix(f.name, ".rlog") {
			segments += 1
		}
	}
	return
}

@(private = "file")
version_file :: proc(fs: ^Mem_FS, seg_no: u32) -> ^Mem_File {
	path_buf: [64]u8
	path := segment_path(path_buf[:], VSTORE, seg_no)
	for &f in fs.files {
		if f.name == path {
			return &f
		}
	}
	return nil
}

// set_version re-encodes one segment's header at `version`, CRC made
// good: a sound header of another format over sound records.
@(private = "file")
set_version :: proc(fs: ^Mem_FS, seg_no: u32, version: u32) {
	f := version_file(fs, seg_no)
	hdr, err := header_decode(f.data[:])
	assert(err == .None || err == .Bad_Version)
	if err == .Bad_Version {
		// Re-read the fields a Bad_Version decode leaves out.
		hdr.segment = get_u32(f.data[12:])
		hdr.first_epoch = get_u64(f.data[16:])
		hdr.first_fact_id = get_u32(f.data[24:])
		copy(hdr.base_hash[:], f.data[32:64])
	}
	hdr.version = version
	enc: [HEADER_SIZE]u8
	header_encode(hdr, &enc)
	copy(f.data[:HEADER_SIZE], enc[:])
}

// files_image is every file's name and bytes, for proving that a
// refused open wrote, truncated and removed nothing.
@(private = "file")
files_image :: proc(fs: ^Mem_FS) -> string {
	b := strings.builder_make()
	for f in fs.files {
		fmt.sbprintf(&b, "%s\x00%d\x00", f.name, len(f.data))
		strings.write_bytes(&b, f.data[:])
	}
	return strings.to_string(b)
}

@(private = "file")
count_op :: proc(data: rawptr, epoch: u64, kind: Op_Kind, q: rdf.Quad) -> bool {
	(^int)(data)^ += 1
	return true
}

// Expect is one case: the verdict every path must give, the segment
// and version a .Version_Mismatch must name, and the ops log_read may
// have delivered before the halt.
@(private = "file")
Expect :: struct {
	err:     Open_Error,
	segment: u32,
	version: u32,
	ops_min: int,
	ops_max: int,
}

@(private = "file")
expect_every_path :: proc(t: ^testing.T, fs: ^Mem_FS, what: string, want: Expect) {
	before := files_image(fs)
	defer delete(before)

	// verify: the auditor's walk.
	r, tear, err := verify(VSTORE, mem_file_ops(fs))
	testing.expectf(t, err == want.err, "%s: verify answered %v, want %v", what, err, want.err)
	testing.expectf(t, tear.kind == .None, "%s: verify reported a tear %v", what, tear)
	if want.err == .Version_Mismatch {
		testing.expectf(t, r.segments == want.segment, "%s: verify named segment %d, want %d", what, r.segments, want.segment)
		testing.expectf(t, r.version == want.version, "%s: verify found version %d, want %d", what, r.version, want.version)
	}

	// log_read: the decoded walk, which delivers as it goes.
	delivered: int
	r, tear, err = log_read(VSTORE, mem_file_ops(fs), Log_Consumer{data = &delivered, op = count_op})
	testing.expectf(t, err == want.err, "%s: log_read answered %v, want %v", what, err, want.err)
	testing.expectf(t, tear.kind == .None, "%s: log_read reported a tear %v", what, tear)
	if want.err == .Version_Mismatch {
		testing.expectf(t, r.segments == want.segment, "%s: log_read named segment %d, want %d", what, r.segments, want.segment)
		testing.expectf(t, r.version == want.version, "%s: log_read found version %d, want %d", what, r.version, want.version)
	}
	testing.expectf(
		t,
		delivered >= want.ops_min && delivered <= want.ops_max,
		"%s: log_read delivered %d ops before the verdict, want %d..%d", what, delivered, want.ops_min, want.ops_max,
	)

	// store_open: the application's open. A refusal leaves every byte
	// where it was — no recovery, no HEAD, no note — and no store.
	s: Store
	tear, err, _, _ = store_open(&s, VSTORE, mem_file_ops(fs))
	testing.expectf(t, err == want.err, "%s: store_open answered %v, want %v", what, err, want.err)
	testing.expectf(t, tear.kind == .None, "%s: store_open reported a tear %v", what, tear)
	if err == .None {
		store_close(&s)
		return
	}
	after := files_image(fs)
	defer delete(after)
	testing.expectf(t, before == after, "%s: a refused store_open changed the store's files", what)
}

@(test)
test_version_mismatch_every_path :: proc(t: ^testing.T) {
	fs: Mem_FS
	defer mem_fs_destroy(&fs)
	n := version_store(t, &fs)
	if !testing.expectf(t, n >= 3, "the store rotated into several segments (%d)", n) {
		return
	}
	saved := make([][HEADER_SIZE]u8, n)
	defer delete(saved)
	for i in 1 ..= n {
		copy(saved[i-1][:], version_file(&fs, i).data[:HEADER_SIZE])
	}
	restore :: proc(fs: ^Mem_FS, saved: [][HEADER_SIZE]u8) {
		for &h, i in saved {
			copy(version_file(fs, u32(i+1)).data[:HEADER_SIZE], h[:])
		}
	}

	// The store as written: every header at this build's version, and
	// the walk says so.
	r, _, err := verify(VSTORE, mem_file_ops(&fs))
	testing.expect_value(t, err, Open_Error.None)
	testing.expect_value(t, r.version, u32(LOG_FORMAT_VERSION))

	// Written by a later format, every segment: refused at segment 1,
	// before anything is delivered.
	for i in 1 ..= n {
		set_version(&fs, i, LOG_FORMAT_VERSION + 1)
	}
	expect_every_path(t, &fs, "next version", {.Version_Mismatch, 1, LOG_FORMAT_VERSION + 1, 0, 0})
	restore(&fs, saved)

	// Written by an earlier format — what this build meets in a store
	// an older build wrote.
	for i in 1 ..= n {
		set_version(&fs, i, LOG_FORMAT_VERSION - 1)
	}
	expect_every_path(t, &fs, "previous version", {.Version_Mismatch, 1, LOG_FORMAT_VERSION - 1, 0, 0})
	restore(&fs, saved)

	// Mixed: every segment this build's but the last, which a later
	// format wrote. store_open refuses the whole log rather than
	// booting the part before it; log_read has delivered that part,
	// and its verdict says it is not the log (log.md par. 10).
	set_version(&fs, n, LOG_FORMAT_VERSION + 1)
	expect_every_path(t, &fs, "mixed, last segment", {.Version_Mismatch, n, LOG_FORMAT_VERSION + 1, 1, VASSERTS - 1})
	restore(&fs, saved)

	// Mixed in the middle: segment 2 of n.
	set_version(&fs, 2, LOG_FORMAT_VERSION + 1)
	expect_every_path(t, &fs, "mixed, segment 2", {.Version_Mismatch, 2, LOG_FORMAT_VERSION + 1, 0, VASSERTS - 1})
	restore(&fs, saved)

	// Damaged: the version field of segment 1 changed and the CRC left
	// stale. Not another version, whatever the field now reads.
	version_file(&fs, 1).data[11] ~= 0x01
	expect_every_path(t, &fs, "damaged version, segment 1", {.Bad_Header, 0, 0, 0, 0})
	restore(&fs, saved)

	// Damaged in the last segment, which holds records, so it is not
	// a husk either: still Bad_Header.
	version_file(&fs, n).data[11] ~= 0x01
	expect_every_path(t, &fs, "damaged version, last segment", {.Bad_Header, 0, 0, 0, VASSERTS - 1})
	restore(&fs, saved)

	// Restored, the store opens as it did.
	expect_every_path(t, &fs, "restored", {.None, 0, 0, VASSERTS, VASSERTS})
}
