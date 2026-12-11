# odin-rdf-record

A tamper-evident RDF **system of record** for Odin: an append-only, hash-chained,
segmented log is the only durable representation of the dataset, and everything
queryable — a pointer-free fact table, a dictionary arena, sorted permutations —
is a memory-resident projection rebuilt from it by replay on every start. The
running store is a cache of the record, never a second authority. What that
buys, in order of why the repository exists:

- **Independent verifiability.** The chain over epochs is checkable by a third
  party from the format specification alone — framing, CRC-32C, SHA-256,
  big-endian integers — without this repository's code. Verification runs on
  every start, not as a scheduled job.
- **History by construction.** Nothing is ever deleted or rewritten; every
  generation of every quad keeps its `[Assert, Retract)` interval, so "who
  changed what, and when, and why" is a range scan, and every answer is
  checkable against the hash chain.
- **Attributed, atomic change.** One committed transaction is one epoch,
  carrying actor and reason as ordinary RDF terms — the *why* of a change is
  itself data.
- **Epoch-pinned reads.** A snapshot is a value, not a lock or a transaction;
  any historical epoch is readable at any time, at no retention cost.

## Status: the store boots and accepts changesets — log, projection, read API, `apply`

The log layer is real (RECORD-I-0001, 2026-08-19): the encoding layer with
golden vectors computed independently of the code, the single-writer append
path (append → fsync → acknowledge, crash-swept at every operation cut
point), the open path (full chain verification at every open, torn-tail
recovery under the position rule), replay through a consumer seam the
resident store binds to, and the `record` CLI (`verify`, `dump`,
`head`). The proof layer is part of the suite, not a promise: an
independent Python verifier written from `log.md` alone
([`tests/verify/rdflog_verify.py`](tests/verify/rdflog_verify.py)) must
agree with the Odin implementation verdict for verdict over a shared fault
corpus on every `make test`.

The resident store is real too (RECORD-I-0002, 2026-08-20): `store_open`
boots end to end — recovery, replay into the pointer-free fact table and
dictionary arena, the six radix-sorted permutations, one atomic
publication, and the writer resumed from the verified walk to continue
the chain (crash-swept across the restart, byte-identical to a writer
that never stopped). Reads go through refcounted epoch-pinned snapshots:
`Match` as binary-searched prefix ranges, streaming iteration under
origin/graph/epoch filters, `Resolve` with the cheap miss, zero-copy
`Bytes` and codec-backed `Term` — every pattern shape proven against a
brute-force oracle. Measured on the synthetic ISMS corpus (~4×10⁵ ops,
~10⁵ terms, optimized build, Apple Silicon dev machine): **full boot
246 ms bulk-loaded / 325 ms fully hand-edited** against the vision's
sub-second criterion, resident footprint **22.9 / 25.9 MB** against
`api.md` §10's ~26–29 MB budget.

Not yet built: `Apply` — the write path with its live-quad preconditions
and the validation hook — the next initiative. *(Superseded 2026-08-20,
RECORD-I-0003: `apply` is the one write path — a changeset of asserts and
retracts in RDF terms, the live-quad preconditions judged against head and
the changeset's own earlier ops, the resident mutation made before the
fsync in state no reader can observe and rolled back exactly on failure,
then append, fsync, publish. The validation hook is a `Validator` wired
once at `store_open`; the default, no validator, is the consumer's stated
posture, and the store alone guarantees only "no epoch commits unjudged
when a judge is wired". Under `Enforce` a refusal writes nothing; under
`Record` the epoch commits and `conforms` reports the verdict — **the log
does not record that a judge objected**; a consumer that wants the verdict
durable writes it as facts.)* The founding documents in
[`doc/design/`](doc/design/) remain the spec: the on-disk format
([`log.md`](doc/design/log.md)), the resident layout and the
pattern-matching API ([`api.md`](doc/design/api.md)), and the premises
both inherit ([`architecture.md`](doc/design/architecture.md)).
`.metis/vision.md` is the strategic source of truth, and the ADRs under
`.metis/adrs/` record the decisions frozen at first write — the format
holds real bytes, so they are no longer revisable.

The write path is real (RECORD-I-0003, 2026-08-20): `apply` is the one
entrance — a changeset of asserts and retracts in RDF terms, refused with a
typed error naming the op where `log.md` §5.3 forbids it, applied to
writer-private state before the fsync and rolled back exactly on failure,
then appended, fsynced, published; a `Validator` seam wired at `store_open`
that sees the post-state as an ordinary snapshot before a byte is durable;
`record/ingest` for Turtle, N-Triples, TriG and N-Quads; an in-memory
`File_Ops` for tests and scratch; and a read path proven safe under a live
writer (the acquire mutex, the published term index). What the log does
**not** record: that a validator objected under `Record` mode — the
verdict is returned, not written. Measured (optimized, Apple Silicon dev
machine, memory seam): **one commit of one or two ops at 4×10⁵ facts costs
31–35 ms** (means over two runs; min 30.5, max 36.2, 24 commits each), the six-permutation
rebuild of `RECORD-A-0005`'s flat copy-on-write being nearly all of it;
the ISMS corpus as one changeset commits in 222–267 ms; resident footprint
**21.2 MB** at 4×10⁵ facts and 5×10⁴ terms (20.0 / 23.0 MB booted from the
generator's logs, down from 22.9 / 25.9 MB once the term map went). On the
production seam a commit adds the disk's fsync.

RDF 1.2's two term kinds arrived on 2026-08-25 (RECORD-I-0004), and with
them **format version 2** — the first time the format has moved. A
**triple term** is tag `0x07`, three on-disk component ids in the layout
`architecture.md` §11.3 specified when it reserved the byte; a **literal
with a base direction** is tag `0x08`. The intern recurses, and §5.2's
rule that a reference is defined before the term naming it is now
transitive: asserted on the write path, refused on the replay path, which
is what keeps a hostile log's recursion finite. Taking a triple term apart
costs a tag check and three reads out of the arena
(`snapshot_triple_parts`) — the components are the encoding, so no
materialisation and no dictionary lookups. `snapshot_kind` gained
`.Triple`, and `snapshot_term_destroy` is the verb that frees whatever
`snapshot_term` returned, a decoded triple term being the one kind that
owns everything in it. **Version 2 does not read version 1 and there is no
migration**, the format's standing rule; what did not move is the proof
layer, which still has both verifiers agreeing verdict for verdict over
logs that now contain both new tags. Proven against the W3C rdf12 eval
suites end to end: 29 turtle and 25 trig documents, every one carrying a
triple term, every one committing.

**2026-09-04 — `v0.8.0`: the permutations are B+trees; a commit is 0.24 ms.**
Every `apply` had been re-sorting all seven permutations from scratch, 37 ms
of a 37.5 ms commit at 4×10⁵ facts with 20 MB allocated transiently. Each
permutation is now a copy-on-write B+tree of fact ids — leaves hold ids only,
so the resident size is what it was, 11.1 MB packed — and a commit copies the
leaf and ancestors each insert touches: **0.24 ms** mean on the memory seam,
0.43 MB transient, matches 10–30% faster, scans unchanged. Boot still sorts
and then packs the trees full, 1 ms on top of the sort, because building by
inserting during replay was measured at 13× the cost. Not a format change;
neither engine changed a line. `RECORD-A-0012` records the decision and
`record/btree_bench_test.odin` the numbers.

**2026-12-06 — `v0.11.0`: `LOG_FORMAT_VERSION` is public, and a store of
another version is not reported as damaged.**
The log format's version, `2`, was a private constant beside the format's
magic; it is exported now, so an application can tell a release that changes
what is on disk from one that does not without reading release notes — the tag
moves for both. Its rule is its contract: it is raised **exactly when bytes a
writer puts on disk change meaning, or a reader stops accepting bytes it
accepted** (the segment header, the framing, the record bodies, the hash chain —
`log.md` §§3–6), and **never for a release that changes neither**. With it,
**`Open_Error.Version_Mismatch`**: a segment whose header is sound but carries
another version had answered `.Bad_Header`, the same as a damaged header, so an
application could not tell "migrate this store" from "restore it", nor read the
version it had found. `store_open`, `verify` and `log_read` now answer the new
member for it, with the version in the new `Verify_Result.version`; a damaged
header is still `.Bad_Header`; `rdfrecord` prints the version found and the
independent verifier answers `version-mismatch <segment> <version>`. **An API
change**: an exhaustive `switch` on `Open_Error` stops compiling until it
handles `.Version_Mismatch`. Not a format change: the version is the same `2`,
a `v0.10.1` store reads and writes identically, and the exported surface grows
by one name, `LOG_FORMAT_VERSION`. `log.md` §3 now states which part of a
header every version keeps, so any reader can tell another version from
damage. See [Keeping stores across releases](#keeping-stores-across-releases).

**2026-12-11 — `v0.12.0`: `mem_fs_clone`, an independent copy of a memory
seam.**
A store written and validated once over a `Mem_FS` can now be opened many
times over copies of its files: `mem_fs_clone` returns a `Mem_FS` holding every
file at the same slot with the same name and bytes, a removed file's blank slot
kept blank, so a handle names the same file in both and a store over the copy
reads the same epochs, term ids and facts. Afterwards the two share nothing.
What it is for is seeding once and opening many — a test suite that would
otherwise validate the same seed for every test, or reimplement `File_Ops` to
copy one. The allocator rule `Mem_FS` already followed is now stated on it.
Not a format change: `LOG_FORMAT_VERSION` stays `2`, and the exported surface
grows by one name.

## Position in the family

> **Amended 2026-08-20 (RECORD-I-0003).** The paragraph and table below
> record the founding stance and stand as written. On 2026-08-20 the family
> decided to move odin-rdf-shacl and odin-rdf-sparql off odin-rdf-store and
> onto this repository — shacl first, sparql second — and to retire
> odin-rdf-store afterwards; the siblings adapt to this store, not the
> reverse. The comparison remains accurate; "not a replacement" no longer
> describes the plan.

A second store, beside [odin-rdf-store](https://github.com/odin-rdf/odin-rdf-store),
not a replacement for it and not a fork of it. The two answer different
premises and share no contracts:

|  | odin-rdf-store | odin-rdf-record |
|---|---|---|
| durable form | LMDB B+tree, format v2 | append-only hash-chained log |
| read model | a read transaction *is* the snapshot (`STORE-A-0007`) | a refcounted `Snapshot` over immutable resident structures (`RECORD-A-0005`) |
| indices | on disk, three permutations | in memory, rebuilt by replay |
| history | epoch-suffixed index keys, `match_history` | every fact generation resident, one prefix range |
| verifiability | trusts the backend | third-party chain verification, by design |

Both consume [odin-rdf-parser](https://github.com/odin-rdf/odin-rdf-parser) and
nothing else. [odin-rdf-shacl](https://github.com/odin-rdf/odin-rdf-shacl) and
[odin-rdf-sparql](https://github.com/odin-rdf/odin-rdf-sparql) target the
store today; the snapshot read API here is real as of 2026-08-20, and
consuming it is future work tracked on their side.

## Layout

```
record/         the package: log, replay, resident store, snapshot API, apply
record/ingest/  opt-in: parsed Turtle/N-Triples/TriG/N-Quads documents → []Op
tool/           rdfrecord, the CLI: verify, dump, head, stats — the auditor's read surface
doc/design/     the founding documents (the spec; see doc/design/README.md)
.metis/         vision, ADRs, initiatives — the why behind the contracts
```

## Example

Open a store, turn a document into ops, commit them as one epoch
(compiled and asserted in [`tests/readme`](tests/readme)):

```odin
fs: rec.Mem_FS // tests and scratch; rec.posix_file_ops() for a directory on disk
s: rec.Store
_, err, _, _ := rec.store_open(&s, "store", rec.mem_file_ops(&fs))
ops, ierr := ingest.turtle(transmute([]byte)string(SOURCE), nil, context.allocator, blank_prefix = "upload-1/")
epoch, _, aerr := rec.apply(&s, {ops = ops, actor = rdf.IRI("http://example.org/alice")})
ingest.ops_destroy(ops, context.allocator)
rec.store_close(&s)
```

`record/ingest` is a subpackage so that the core links no parser unless a
consumer asks for one; `blank_prefix` scopes a document's blank-node labels
(decision 4 of RECORD-I-0003: labels are interned as given, so scoping is
the loader's job and the prefix makes them predictable for a later
retract). The ops own their terms — the parser's validity contract does not
allow borrowing past a statement — and `apply` copies what it interns.

## Commands

```
make test    # the test suite (builds the CLI first; tests/tool drives it)
make check   # vet every package with -vet -strict-style
make tool    # build the rdfrecord CLI into build/rdfrecord
make install # build it optimized and install it into ~/.local/bin
make help    # list targets
make clean   # remove build/
```

`make test` needs `python3`: the cross-implementation suite runs the
independent verifier in `tests/verify/` over a fault corpus and requires
both implementations to agree verdict for verdict.

The CLI is the read surface an auditor gets (`log.md` §12 q6). It installs
as `rdfrecord` — the name it carries on PATH beside the family's other
tools; `make install INSTALL_DIR=/usr/local/bin` for a system install:

```
build/rdfrecord verify <dir>                    # full chain verification; head hash and last epoch
build/rdfrecord head <dir>                      # derived head beside the advisory HEAD file
build/rdfrecord dump [--format=nquads|json] <dir>   # every fact operation, terms resolved
build/rdfrecord stats [--format=plain|json] [--prefix=<iri>] <dir>   # live facts, graph count, rdf:type class census
```

All four are read-only, and that is a constraint rather than an
observation: none of them opens the store. `stats` in particular could be
answered in a handful of calls from a booted store — `range_len` is O(1) —
and is folded from the log instead, because `store_open` recovers, resumes
the writer, rewrites `HEAD` and can append an environment note, and an
auditor's tool must not mutate the thing it is auditing. Over a 4×10⁵-op,
2.8×10⁵-fact store that costs ~0.6 s and ~82 MB, against a 0.37 s / 35 MB
walk underneath it and a 273 ms boot; the gap is a term dictionary rebuilt
in the tool, because `log_read` decodes ids into terms and drops the ids
(`RECORD-T-0051`).

Exit codes: 0 clean, 2 a torn tail was found (reported, never repaired
here), 1 anything else. A dump renders the log — the sequence of
operations, retractions marked as events — not the graph they produce;
`stats` renders what those operations leave live, which is the other
question. Graphs are counted rather than listed: a deployment gets one
graph per organizational workspace named by a UUID, so the list said
nothing and buried the class census. `epochs` is both the commit count
and the store's current epoch coordinate — the format's contiguity rule
makes them the same number — so it is printed once. `--prefix` restricts that census to
class IRIs with a given prefix, and `rdf:type` is the one vocabulary
assumption anywhere in this repository — it lives in the tool, where a
census is a convenience rather than a contract.

There is deliberately no `Term_ID` width matrix here: this store fixes both of
its ID widths by design — `u64` on disk, `u32` resident with an inline range —
because the inline encoding is frozen at first write (`api.md` §3.3) and a
build-time knob would put that freeze at the mercy of a flag.

The three resident id spaces are three distinct types — `Term_ID` (a term,
dictionary or inlined), `Fact_ID` (a position in the fact table) and `Epoch` (a
commit number) — all `u32` underneath. `Pattern`, `Quad` and `Fact` carry
`Term_ID`s; `scan_next` yields and `snapshot_fact` takes a `Fact_ID`; `store_at`
and `Snapshot.epoch` are `Epoch`. A fact id where a term id goes does not
compile; a conversion is spelled out where one is meant.

## Keeping stores across releases

A build reads the log format it writes and no other: `verify`, `log_read` and
`store_open` refuse a segment whose header carries another version, and nothing
migrates a log between versions. The version is `LOG_FORMAT_VERSION`, and it
moves only when the format does — exactly when bytes a writer puts on disk
change meaning, or a reader stops accepting bytes it accepted; never for a
release that changes neither, whatever its tag. An application that keeps
stores across library releases holds it beside its pin (compiled in
[`tests/readme`](tests/readme)):

```odin
#assert(rec.LOG_FORMAT_VERSION == 2, "the record's log format moved: refuse or migrate stores written at 2 before bumping")
```

so that a pin bump which changes the format fails the build rather than the
first open of a store an older build wrote. The rule is stated with the field
it governs, in [`log.md`](doc/design/log.md) §3.

At run time, a store of another version is told apart from a damaged one.
`store_open`, `verify` and `log_read` answer **`.Version_Mismatch`** for a
segment whose header is sound — magic and CRC hold, the part of the header
every version keeps — but carries another version, and **`.Bad_Header`** only
for a header that is damaged, whatever its version field reads. A store with
one such segment among others is refused whole, never booted up to it, and a
refused open writes nothing. `verify` names the version found and the
segment carrying it, in `Verify_Result.version` and `.segments`:

```odin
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
```

The `rdfrecord` CLI says the same on stderr — `Version_Mismatch: segment
000001 is log format version 3; this build reads version 2` — exiting 1 like
every halting verdict, and the independent verifier answers
`version-mismatch <segment> <version>`.

## License

MIT — see [LICENSE](LICENSE).
