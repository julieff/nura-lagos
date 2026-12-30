# Mainline modem, stage 2: handshake, files and AT

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The modem finishes starting, gets its files from our own service, and answers `AT` with `OK`.

**Architecture:** The kernel driver from stages 0 and 1 learns to pass messages through the rings and answers the modem's first message. It keeps control, system and RPC messages to itself, gives file messages to one device node and AT to a WWAN port. A small C program answers the file messages from a private copy.

**Tech Stack:** Linux 7.4 (`linux-lagos`, branch `lagos-modem`), KUnit, WWAN core, C, POSIX shell.

**Spec:** `docs/superpowers/specs/2026-12-29-mainline-modem-design.md`. Reference for behaviour: `work/stock-dm/drivers/misc/mediatek/eccci`; file messages: `work/modem-notes/fs-protocol.md` (notes, not published).

## Global Constraints

- `nvram`, `nvdata`, `nvcfg`, `protect1`, `protect2`, `persist` and `proinfo` are never written. The four that are read (`nvdata`, `nvcfg`, `protect1`, `protect2`) get `blockdev --setro` and are never mounted: their file systems have unfinished journal entries, so a read-only mount would either write or show old files. The whole partition is copied, and the copy is mounted and repaired.
- In this stage the copy lives in the phone's RAM (`/tmp/modem`), so nothing the modem writes survives a restart.
- No IMEI, IMSI, phone number, file content or calibration in logs, commits or messages. File names may be shown.
- No SIM in the phone. The only AT commands sent are `AT` and `ATE0`. Nothing that turns the radio on.
- First phone only. U-Boot shows no serial: ask the owner which phone is connected. Test from RAM with `tools/dev/boot-linux.sh`.
- Messages from the modem are untrusted: every length, count, index and channel is checked before use.
- Every wait has a time limit. Three disproved explanations for one failure: stop and collect evidence.
- Closed programs are read for comparison, never packaged and never copied into our code.
- Kernel commits as `julieff <julieff@users.noreply.github.com>`, ending `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`.

## Review Focus

1. The modem crashes or its watchdog bites while the service or an AT client waits: readers get an error, the modem is switched off, a new start works (Task 5).
2. A ring's positions, lengths or markers are damaged: that queue stops with an error, nothing is read or written outside it (Task 1).
3. A file path tries to leave its directory (`..`, unknown drive, a symbolic link): refused (Task 4).
4. The file service is killed at any moment: the modem stops, the kernel keeps running, a restart of the service works (Task 3).
5. The modem sends faster than anyone reads: messages wait in the ring, no unlimited memory use (Task 3).

---

### Task 1: Read and write the rings

**Files:** Create `mtk_ccci_ring.{c,h}`; modify `mtk_ccci_test.c`, `Makefile` (all in `linux-lagos/drivers/net/wwan/mtk_ccci/`).

**Interfaces:**
- Consumes: `mtk_ccci_rings_init(region, size, sizes, offs)`.
- Produces:
  - `struct mtk_ccci_ring { void *ctl; const void *rx; void *tx; u32 rx_len, tx_len; };` The lengths come from our table, never from shared memory.
  - `int mtk_ccci_ring_read(struct mtk_ccci_ring *r, void *buf, size_t size)`: message length; `-ENODATA` empty, `-EBADMSG` damaged, `-EMSGSIZE` larger than `size`.
  - `int mtk_ccci_ring_write(struct mtk_ccci_ring *r, const void *msg, size_t len)`: 0, `-EAGAIN` full, `-EMSGSIZE` can never fit.
  - `struct mtk_ccci_hdr { __le32 data0, len; __le16 channel, seq; __le32 extra; };` (16 bytes; bit 15 of `seq` is a flag of the modem's).

A packet is `0xAABBAABB`, length, message padded to 8 bytes, `0xCCDDEEFF` twice. One slot stays free. The write position is stored after the data with `dma_wmb()`; the read side uses `dma_rmb()`.

- [ ] **Step 1: Write the failing tests:** round trip of 16, 17 and 3456 bytes; a message across the end of the ring; full ring gives `-EAGAIN` and leaves the positions alone; positions beyond the length, a wrong first or last marker, a length of 0, below 16, or above what is available give `-EBADMSG`; two messages come out in order.
- [ ] **Step 2: Run** `.superpowers/sdd/2026-12-29-mainline-modem-stages-0-1/kunit.sh`. Expected: build failure, functions undefined.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run again.** Expected: 18 earlier and all new tests pass.
- [ ] **Step 5: Commit** `net: wwan: mtk_ccci: pass messages through the rings`.

### Task 2: Answer the first message

**Files:** Create `mtk_ccci_hs.{c,h}`; modify `mtk_ccci_ccif.c`, `mtk_ccci_main.c`, `mtk_ccci_layout.h`, `mtk_ccci_test.c`, `tools/dev/check-modem.sh`.

**Interfaces:**
- Consumes: Task 1; `cc->hs1`.
- Produces: `int mtk_ccci_hs_answer(const void *hs1, void *runtime, size_t size)`; `void mtk_ccci_hs_query(void *msg, u32 nc_modem, u32 nc_size, u32 c_modem, u32 c_size)`; `int mtk_ccci_send(struct mtk_ccci *cc, u16 channel, void *msg, size_t len)`; states `MTK_CCCI_HANDSHAKE1` then `MTK_CCCI_READY`; `status` lists messages per channel number.

Values: runtime area at `0xe800` in the uncached area, 0x800 bytes for us, then 0x800 for the modem. Entry: id, support byte, 2 zero bytes, length, data. We support feature 0 (boot information: channel 0, start id 0, attributes 2, 0), 1 (crash area), 7 (random number), 10 (bits 0 and 1: sequence numbers, status polling), 11 (time) and 27 (no data). Every other optional feature is answered with "not supported" (mask 1) and no data. A feature the modem *requires* and we lack stops the start with `-EOPNOTSUPP`. The query uses the v2.1 layout (`share_memory_support` 2, because of feature 27), sent through the mailbox memory on channel 15 with header word 3 `MD_INIT_CHK_ID`. Handshake 2 is a control message (channel 0) with word 1 zero and without that id.

- [ ] **Step 1: Write the failing tests:** the answer to the phone's real list (`02`, 34 times `03`, zeros) starts with feature 0 required and holds each supported feature once; a list requiring feature 9 gives `-EOPNOTSUPP`; a buffer that is too small gives `-ENOSPC`; the query's patterns, addresses and sizes for the phone's areas; handshake 2 is told apart from handshake 1.
- [ ] **Step 2: Run.** Expected: build failure.
- [ ] **Step 3: Implement.** The interrupt handler only notes which queues have messages; a work item reads them. Messages nobody handles are counted per channel, and for channels 14 and 32 the operation number too.
- [ ] **Step 4: Run again; build with `W=1` and sparse.** Expected: pass, no warnings.
- [ ] **Step 5: On the phone:** `check-modem.sh answer`. Expected: messages after the answer, on channel 14 (files) at least, and no watchdog. Write the operations and channels seen into the spec. If handshake 2 arrives without files, say so there: Task 4 then needs less.
- [ ] **Step 6: Commit** `net: wwan: mtk_ccci: answer the modem's first message`.

### Task 3: System messages, RPC and the file device

**Files:** Create `mtk_ccci_rpc.c`, `mtk_ccci_files.c`; modify `mtk_ccci_main.c`, `mtk_ccci_test.c`, `check-modem.sh`.

**Interfaces:**
- Consumes: `mtk_ccci_send`, the work item from Task 2.
- Produces: `/dev/mtk_ccci_files` (misc device, mode 0600, one user at a time). `open` starts the modem, the last close stops it. `read` gives one whole message with its 16-byte header, `write` takes one; `poll` works. After a stop or crash `read` returns 0 and `write` fails with `EPIPE`. Also `int mtk_ccci_rpc_answer(const void *req, size_t len, void *reply, size_t size)`.

RPC replies: operation `| 0xffff0000`, count, pieces. All requests get the reply for "unknown operation" (one piece, `FS_NO_OP`) until the phone shows which ones matter; each kind is logged once, by number. System messages are counted; the battery request is answered with the voltage in millivolts.

- [ ] **Step 1: Write the failing tests:** an unknown RPC gives the error reply with the same index; an RPC with too many or too long pieces is rejected; a write with a wrong channel, a length above 3472 or below 24 gives `-EINVAL`.
- [ ] **Step 2: Run.** Expected: failure.
- [ ] **Step 3: Implement.** Messages stay in the ring until the reader has room for them.
- [ ] **Step 4: Run again; `W=1`, sparse.** Expected: pass.
- [ ] **Step 5: On the phone:** `check-modem.sh files`: open starts the modem and one message can be read; a second open gives `EBUSY`; killing the reader switches the modem off; ten rounds; `rmmod` while open is refused. Expected: PASS, no kernel warning.
- [ ] **Step 6: Commit** `net: wwan: mtk_ccci: hand file requests to user space`.

### Task 4: The file service

**Files:** Create `aports/motorola-lagos-modem/{lagos-modem-files.c,modem-proto.c,modem-proto.h,test-modem-files.c,lagos-modem-copy}`; modify `tools/dev/check-modem.sh`.

**Interfaces:**
- Consumes: `/dev/mtk_ccci_files`; the operations seen in Task 2.
- Produces: `lagos-modem-copy DIR` (sh, root): copies the four partitions as in Global Constraints, mounts the copies, takes the modem's directories from them (mode 0700) and removes the partition copies. Any failed step stops it; a half copy is never served. `lagos-modem-files DIR [DEVICE]`: serves them; logs operation, path and result.
- `int proto_parse(const void *msg, size_t len, struct request *r)`, `int proto_path(int dir, const void *utf16, size_t len, char *out, size_t size)`, `ssize_t proto_reply(...)`.

Drives: `Z` nvdata/md, `V` nvdata/md_cmn, `X` protect1/md, `Y` protect2/md, `S` nvcfg. Read-only: `W`, `R`, `T` (firmware and settings). `U` and `Q` start empty. `O` (md_sec) and all others: "not found". Opening uses `openat2` with `RESOLVE_BENEATH | RESOLVE_NO_SYMLINKS`. One-time programmable memory (0x101d to 0x1020) and the write part of 0x1023 always get an error.

- [ ] **Step 1: Read the missing details** from `ccci_mdinit` into the notes: open flags, seek origins, error numbers, the find structures, 0x1022, 0x1024 and 0x1026. Only for operations that Task 2 saw, plus open, seek, read, write, close, size, delete, rename, make directory and find.
- [ ] **Step 2: Write the failing tests** (run on the PC with address and undefined-behaviour checks): each operation on a made-up directory; `Z:\..\x`, `Z:\a\..\..\x`, a path without an end, an unknown drive and a symbolic link are refused; 0 to 7 pieces, a piece longer than the message; a file of 10000 bytes read and written in several messages.
- [ ] **Step 3: Run** `make -C aports/motorola-lagos-modem test`. Expected: failure.
- [ ] **Step 4: Implement, run again.** Expected: pass. Then 60 seconds of random input to `proto_parse` without a finding.
- [ ] **Step 5: On the phone:** note the checksums of the four partitions, copy, start the service, `check-modem.sh ready`. Expected: handshake 2 within 60 s, state `ready`, no unknown operation, and the checksums unchanged afterwards. The checksums are compared on the phone and not printed.
- [ ] **Step 6: Commit** in the main repo, after the owner agrees.

### Task 5: Crashes and a clean stop

**Files:** Modify `mtk_ccci_main.c`, `mtk_ccci_power.c`, `check-modem.sh`.

**Interfaces:** Produces: state `failed` with everything off after a crash; no automatic restart by the driver (the service manager does that); `power` refuses a start with `-EIO` when the domain did not switch off.

- [ ] **Step 1: Extend the check first:** `check-modem.sh crash` makes the modem stop itself with the debug request that MediaTek's driver uses (mailbox channel 21). Expected now: FAIL, the driver does not notice.
- [ ] **Step 2: Implement:** crash messages (channels 16 to 19) and the watchdog queue one work item that wakes readers and stops the modem; a genpd notifier records whether the domain went off; a reboot notifier stops the modem before kexec.
- [ ] **Step 3: On the phone:** `crash`, then `ready` again, then `cycle`, `misuse` and `sleep`. `idle` now checks all eight clocks and both supplies. Expected: PASS.
- [ ] **Step 4: Commit** `net: wwan: mtk_ccci: stop the modem after a crash`.

### Task 6: AT

**Files:** Create `mtk_ccci_at.c`; modify `mtk_ccci_main.c`, `check-modem.sh`.

**Interfaces:** Consumes: `mtk_ccci_send`, `ready` state. Produces: one `WWAN_PORT_AT` port through `wwan_create_port()`, on channels 10 (from the modem) and 12, queue 5, only while the state is `ready`.

- [ ] **Step 1: Extend the check first:** `check-modem.sh at` sends `AT\r` ten times to `/dev/wwan0at0` and wants `OK` within 5 s each time. Expected: FAIL, no such device.
- [ ] **Step 2: Implement**, with flow control through `wwan_port_txoff()` and `wwan_port_txon()`.
- [ ] **Step 3: On the phone:** `at`. Expected: PASS. Then killing the file service with the port open gives the client an error, and a new start brings the port back.
- [ ] **Step 4: Everything once more:** all checks of `check-modem.sh`, `check-wifi.sh`, `check-bluetooth.sh`. Expected: PASS.
- [ ] **Step 5: Commit** `net: wwan: mtk_ccci: offer an AT port`, and record the results in the spec.

**Stage 2 is done here.** Stage 3 needs a SIM and gets its own plan.
