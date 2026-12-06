// The README's example, compiled and asserted here so the documentation
// cannot drift from the real API — the family convention.
package readme

import "core:fmt"
import "core:testing"

import rec "../../record"
import ingest "../../record/ingest"
import "rdf:rdf"

SOURCE :: `
@prefix ex: <http://example.org/> .
ex:alice a ex:Person ; ex:name "Alice"@en .
`

// The README's "Keeping stores across releases" check, verbatim: an
// application's build-time hold on the log format it keeps stores in.
#assert(rec.LOG_FORMAT_VERSION == 2, "the record's log format moved: refuse or migrate stores written at 2 before bumping")

// The README's "Keeping stores across releases" open, verbatim: a store
// of another log format version told apart from a damaged one.
open_kept_store :: proc(s: ^rec.Store, dir: string, ops: rec.File_Ops) -> rec.Open_Error {
	_, err, _, _ := rec.store_open(s, dir, ops)
	if err == .Version_Mismatch {
		// Sound, but written by another format: migrate it, or open it
		// with a build of that format. Not a restore.
		r, _, _ := rec.verify(dir, ops)
		fmt.eprintf("%s: log format %d at segment %d; this build reads %d\n",
			dir, r.version, r.segments, rec.LOG_FORMAT_VERSION)
	}
	// Bad_Header and every other halting verdict are damage: restore.
	return err
}

@(test)
readme_open_kept_store :: proc(t: ^testing.T) {
	fs: rec.Mem_FS
	defer rec.mem_fs_destroy(&fs)
	s: rec.Store
	testing.expect_value(t, open_kept_store(&s, "store", rec.mem_file_ops(&fs)), rec.Open_Error.None)
	rec.store_close(&s)
	// Reopened: the store this build wrote is its own version.
	testing.expect_value(t, open_kept_store(&s, "store", rec.mem_file_ops(&fs)), rec.Open_Error.None)
	rec.store_close(&s)
	r, _, err := rec.verify("store", rec.mem_file_ops(&fs))
	testing.expect_value(t, err, rec.Open_Error.None)
	testing.expect_value(t, r.version, u32(rec.LOG_FORMAT_VERSION))
}

@(test)
readme_example :: proc(t: ^testing.T) {
	// --- the README example, verbatim from here ---
	fs: rec.Mem_FS // tests and scratch; rec.posix_file_ops() for a directory on disk
	s: rec.Store
	_, err, _, _ := rec.store_open(&s, "store", rec.mem_file_ops(&fs))
	ops, ierr := ingest.turtle(transmute([]byte)string(SOURCE), nil, context.allocator, blank_prefix = "upload-1/")
	epoch, _, aerr := rec.apply(&s, {ops = ops, actor = rdf.IRI("http://example.org/alice")})
	ingest.ops_destroy(ops, context.allocator)
	rec.store_close(&s)
	// --- to here ---
	rec.mem_fs_destroy(&fs)
	testing.expect_value(t, err, rec.Open_Error.None)
	testing.expect_value(t, ierr.kind, ingest.Error_Kind.None)
	testing.expect_value(t, aerr, rec.Apply_Error{})
	testing.expect_value(t, epoch, rec.Epoch(1))
}
