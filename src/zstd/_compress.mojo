# Vendored from https://github.com/amarbaro/mojo-libs, libs/zstd/src/zstd/compress.mojo at
# tag zstd-v0.4.2 (commit c32d0cc). Copyright 2026 AMARBARO, licensed under the Apache License 2.0
# (see LICENSE); a port to Mojo of Zstandard (BSD, Meta Platforms, Inc. and affiliates), whose notice is in NOTICE.
# Modified for zstd.mojo: imports renamed; Zenc appends to its `out` buffer instead of writing a file (no FileHandle); the encode_blocks loop tests at the top.
"""zstd compression driver: level parameters (libzstd's clevels.h), the window buffer, frame header, block loop,
checksum. One engine serves compress() over a whole buffer and Compressor over a stream."""
from std.memory import unsafe_memcpy, unsafe_memmove
from ._enc import Enc
from ._fse import hb
from ._finder import dfast, fast
from ._opt import lazy, opt_parse
from ._split import split_block
from ._xxh64 import Xxh64

comptime BLOCK = 1 << 17

def _table() -> List[Int]:
    # per size tier (above 256 KiB, up to 256 KiB, 128 KiB, 16 KiB) and level 0..22: windowLog, chainLog,
    # hashLog, searchLog, minMatch, targetLength, strategy (1 fast .. 9 btultra2)
    return [
        19, 12, 13, 1, 6, 1, 1, 19, 13, 14, 1, 7, 0, 1, 20, 15, 16, 1, 6, 0, 1,
        21, 16, 17, 1, 5, 0, 2, 21, 18, 18, 1, 5, 0, 2, 21, 18, 19, 3, 5, 2, 3,
        21, 18, 19, 3, 5, 4, 4, 21, 19, 20, 4, 5, 8, 4, 21, 19, 20, 4, 5, 16, 5,
        22, 20, 21, 4, 5, 16, 5, 22, 21, 22, 5, 5, 16, 5, 22, 21, 22, 6, 5, 16, 5,
        22, 22, 23, 6, 5, 32, 5, 22, 22, 22, 4, 5, 32, 6, 22, 22, 23, 5, 5, 32, 6,
        22, 23, 23, 6, 5, 32, 6, 22, 22, 22, 5, 5, 48, 7, 23, 23, 22, 5, 4, 64, 7,
        23, 23, 22, 6, 3, 64, 8, 23, 24, 22, 7, 3, 256, 9, 25, 25, 23, 7, 3, 256, 9,
        26, 26, 24, 7, 3, 512, 9, 27, 27, 25, 9, 3, 999, 9, 18, 12, 13, 1, 5, 1, 1,
        18, 13, 14, 1, 6, 0, 1, 18, 14, 14, 1, 5, 0, 2, 18, 16, 16, 1, 4, 0, 2,
        18, 16, 17, 3, 5, 2, 3, 18, 17, 18, 5, 5, 2, 3, 18, 18, 19, 3, 5, 4, 4,
        18, 18, 19, 4, 4, 4, 4, 18, 18, 19, 4, 4, 8, 5, 18, 18, 19, 5, 4, 8, 5,
        18, 18, 19, 6, 4, 8, 5, 18, 18, 19, 5, 4, 12, 6, 18, 19, 19, 7, 4, 12, 6,
        18, 18, 19, 4, 4, 16, 7, 18, 18, 19, 4, 3, 32, 7, 18, 18, 19, 6, 3, 128, 7,
        18, 19, 19, 6, 3, 128, 8, 18, 19, 19, 8, 3, 256, 8, 18, 19, 19, 6, 3, 128, 9,
        18, 19, 19, 8, 3, 256, 9, 18, 19, 19, 10, 3, 512, 9, 18, 19, 19, 12, 3, 512, 9,
        18, 19, 19, 13, 3, 999, 9, 17, 12, 12, 1, 5, 1, 1, 17, 12, 13, 1, 6, 0, 1,
        17, 13, 15, 1, 5, 0, 1, 17, 15, 16, 2, 5, 0, 2, 17, 17, 17, 2, 4, 0, 2,
        17, 16, 17, 3, 4, 2, 3, 17, 16, 17, 3, 4, 4, 4, 17, 16, 17, 3, 4, 8, 5,
        17, 16, 17, 4, 4, 8, 5, 17, 16, 17, 5, 4, 8, 5, 17, 16, 17, 6, 4, 8, 5,
        17, 17, 17, 5, 4, 8, 6, 17, 18, 17, 7, 4, 12, 6, 17, 18, 17, 3, 4, 12, 7,
        17, 18, 17, 4, 3, 32, 7, 17, 18, 17, 6, 3, 256, 7, 17, 18, 17, 6, 3, 128, 8,
        17, 18, 17, 8, 3, 256, 8, 17, 18, 17, 10, 3, 512, 8, 17, 18, 17, 5, 3, 256, 9,
        17, 18, 17, 7, 3, 512, 9, 17, 18, 17, 9, 3, 512, 9, 17, 18, 17, 11, 3, 999, 9,
        14, 12, 13, 1, 5, 1, 1, 14, 14, 15, 1, 5, 0, 1, 14, 14, 15, 1, 4, 0, 1,
        14, 14, 15, 2, 4, 0, 2, 14, 14, 14, 4, 4, 2, 3, 14, 14, 14, 3, 4, 4, 4,
        14, 14, 14, 4, 4, 8, 5, 14, 14, 14, 6, 4, 8, 5, 14, 14, 14, 8, 4, 8, 5,
        14, 15, 14, 5, 4, 8, 6, 14, 15, 14, 9, 4, 8, 6, 14, 15, 14, 3, 4, 12, 7,
        14, 15, 14, 4, 3, 24, 7, 14, 15, 14, 5, 3, 32, 8, 14, 15, 15, 6, 3, 64, 8,
        14, 15, 15, 7, 3, 256, 8, 14, 15, 15, 5, 3, 48, 9, 14, 15, 15, 6, 3, 128, 9,
        14, 15, 15, 7, 3, 256, 9, 14, 15, 15, 8, 3, 256, 9, 14, 15, 15, 8, 3, 512, 9,
        14, 15, 15, 9, 3, 512, 9, 14, 15, 15, 10, 3, 999, 9,
    ]


def set_params(mut e: Enc, level: Int, size: Int):
    """ZSTD_getCParams + ZSTD_adjustCParams for a level (clamped) and a source size (-1 unknown), and fresh tables."""
    var lv = level
    if lv == 0:
        lv = 3
    lv = min(lv, 22)
    var tier = 0
    if size >= 0:
        tier = 3 if size <= 16384 else (2 if size <= 131072 else (1 if size <= 262144 else 0))
    var t = _table()
    var row = t[(tier * 23 + max(lv, 0)) * 7 : (tier * 23 + max(lv, 0)) * 7 + 7]
    e.level = lv
    e.wlog = row[0]
    e.clog = row[1]
    e.hlog = row[2]
    e.slog = row[3]
    e.mml = row[4]
    e.tlen = row[5]
    e.strat = row[6]
    if lv < 0:
        e.tlen = -lv
    if size >= 0:
        var src_log = 6 if size < 64 else hb(size - 1) + 1
        if e.wlog > src_log:
            e.wlog = src_log
    if e.hlog > e.wlog + 1:
        e.hlog = e.wlog + 1
    var cycle = e.clog - (1 if e.strat >= 6 else 0)
    if cycle > e.wlog:
        e.clog -= cycle - e.wlog
    e.wlog = max(e.wlog, 10)
    e.hlog = max(e.hlog, 6)
    e.clog = max(e.clog, 6)
    e.ht = List[UInt32](length=1 << e.hlog, fill=0)
    e.ct = List[UInt32]()
    e.tt = List[UInt8]()
    e.rlog = 0
    if e.strat >= 3 and e.strat <= 5 and e.wlog > 14:
        # libzstd's row finder replaces the hash chain for greedy, lazy and lazy2 on windows over 16 KiB
        # 16 entries of ht are one cache line: both tables get slack so that their rows can start on one
        e.rlog = min(max(e.slog, 4), 6)
        e.ht = List[UInt32](length=(1 << e.hlog) + 16, fill=0)
        e.tt = List[UInt8](length=(1 << e.hlog) + 64, fill=0)
        e.ha = ((64 - (Int(e.ht.unsafe_ptr()) & 63)) & 63) >> 2
        e.ta = (64 - (Int(e.tt.unsafe_ptr()) & 63)) & 63
    elif e.strat >= 2:
        e.ct = List[UInt32](length=1 << e.clog, fill=0)
    if e.strat >= 6:
        e.o.alloc()
        if e.mml == 3:
            e.o.h3 = List[UInt32](length=1 << min(17, e.hlog), fill=0)
    e.boff = 0
    e.upd = 0
    e.reset_frame()


def parse(mut e: Enc, p: ImmPointer[UInt8, _], start: Int, end: Int) -> Int:
    # one copy of the fast and double-fast loops per hash width, as libzstd has: the width is then a constant in them
    if e.strat == 1:
        if e.mml <= 4:
            return fast[4](e, p, start, end)
        if e.mml == 5:
            return fast[5](e, p, start, end)
        if e.mml == 6:
            return fast[6](e, p, start, end)
        return fast[7](e, p, start, end)
    if e.strat == 2:
        if e.mml <= 4:
            return dfast[4](e, p, start, end)
        if e.mml == 5:
            return dfast[5](e, p, start, end)
        if e.mml == 6:
            return dfast[6](e, p, start, end)
        return dfast[7](e, p, start, end)
    if e.strat <= 5:
        if e.rlog == 4:
            return lazy[4](e, p, start, end, e.strat - 3)
        if e.rlog == 5:
            return lazy[5](e, p, start, end, e.strat - 3)
        if e.rlog == 6:
            return lazy[6](e, p, start, end, e.strat - 3)
        return lazy[0](e, p, start, end, e.strat - 3)
    if e.strat == 6:
        return lazy[1](e, p, start, end, 2)
    if e.strat == 9 and e.boff + start == 0 and e.o.llsum == 0 and end - start > 8:
        # btultra2: a first pass over the block only to learn the statistics, then parse again without history
        var r0 = e.r0
        var r1 = e.r1
        var r2 = e.r2
        _ = opt_parse(e, p, start, end, 2)
        e.nseq = 0
        e.nlit = 0
        e.r0 = r0
        e.r1 = r1
        e.r2 = r2
        e.boff += end - start
        e.upd = start
        e.o.nupd3 = start
        for i in range(len(e.ht)):
            e.ht[i] = 0
        for i in range(len(e.ct)):
            e.ct[i] = 0
    return opt_parse(e, p, start, end, 0 if e.strat == 7 else 2)


def put_header(mut out: List[UInt8], wlog: Int, size: Int, checksum: Bool):
    """Frame header; size -1 when unknown."""
    var window = 1 << wlog
    var single = size >= 0 and window >= size
    var fcs = 0
    if size >= 0:
        fcs = (1 if size >= 256 else 0) + (1 if size >= 65792 else 0) + (1 if size >= (1 << 32) else 0)
    for b in [0x28, 0xB5, 0x2F, 0xFD]:
        out.append(UInt8(b))
    out.append(UInt8((fcs << 6) | ((1 if single else 0) << 5) | ((1 if checksum else 0) << 2)))
    if not single:
        out.append(UInt8((wlog - 10) << 3))
    if size >= 0:
        var nb = 1 if (fcs == 0 and single) else (0 if fcs == 0 else (2 if fcs == 1 else (4 if fcs == 2 else 8)))
        var v = size - (256 if fcs == 1 else 0)
        for k in range(nb):
            out.append(UInt8((v >> (8 * k)) & 255))


def rebase(mut e: Enc):
    """Table indices stay in 32 bits: when they get large, subtract a multiple of the chain size from all."""
    var unit = 1 << max(e.clog, 6)
    var corr = (e.boff // unit) * unit
    if corr == 0:
        return
    var h = e.ht.unsafe_ptr()
    for i in range(len(e.ht)):
        var v = Int(h[unsafe_offset=i])
        h[unsafe_offset=i] = UInt32(v - corr) if v > corr else 0
    var c = e.ct.unsafe_ptr()
    for i in range(len(e.ct)):
        var v = Int(c[unsafe_offset=i])
        c[unsafe_offset=i] = UInt32(v - corr) if v > corr else 0
    var t3 = e.o.h3.unsafe_ptr()
    for i in range(len(e.o.h3)):
        var v = Int(t3[unsafe_offset=i])
        t3[unsafe_offset=i] = UInt32(v - corr) if v > corr else 0
    e.boff -= corr


@no_inline
def _raw(mut e: Enc, p: ImmPointer[UInt8, _], pos: Int, bn: Int, mut out: List[UInt8], last: Bool, r0: Int, r1: Int, r2: Int) -> Bool:
    """A block with no match and flat bytes is raw whatever the entropy coders would say: append it, or False."""
    if not e.flat(p.unsafe_offset(pos), bn):
        return False
    var n0 = len(out)
    out.resize(unsafe_uninit_length=n0 + 3 + bn)
    e.savings += bn - e.raw_block(p.unsafe_offset(pos), bn, out.unsafe_ptr().unsafe_offset(n0), last, r0, r1, r2)
    return True


def encode_blocks(mut e: Enc, p: ImmPointer[UInt8, _], start: Int, end: Int, last: Bool, mut out: List[UInt8]):
    """Compresses p[start:end] (p[:start] is history) as blocks of at most 128 KiB, appended to out; the last
    one carries the last-block bit when `last`. start < end."""
    var pos = start
    while pos < end:
        var bn = min(BLOCK, end - pos)
        if end - pos >= BLOCK and e.wlog >= 17 and e.savings >= 3:
            # libzstd cuts a block early where the statistics change (levels: fast 0, dfast 1, greedy and lazy 2,
            # lazy2 and btlazy2 3, the rest 4), once the frame has saved a few bytes
            var lvl = 0 if e.strat == 1 else (1 if e.strat == 2 else (2 if e.strat <= 4 else (3 if e.strat <= 6 else 4)))
            bn = split_block(p, pos, BLOCK, lvl)
        var is_last = last and pos + bn >= end
        if e.boff + pos > (1 << 31):
            rebase(e)
        e.nseq = 0
        e.nlit = 0
        var r0 = e.r0
        var r1 = e.r1
        var r2 = e.r2
        var n0 = len(out)
        if bn >= 16:
            var anchor = parse(e, p, pos, pos + bn)
            if e.nseq == 0 and _raw(e, p, pos, bn, out, is_last, r0, r1, r2):
                pos += bn
                continue
            var tail = pos + bn - anchor
            if e.nlit + tail + 64 > len(e.lits):
                e.lits.resize(unsafe_uninit_length=e.nlit + tail + 64 + len(e.lits))
            unsafe_memcpy(dest=e.lits.unsafe_ptr().unsafe_offset(e.nlit), src=p.unsafe_offset(anchor), count=tail)
            e.nlit += tail
        else:
            if e.nlit + bn + 64 > len(e.lits):
                e.lits.resize(unsafe_uninit_length=e.nlit + bn + 64 + len(e.lits))
            unsafe_memcpy(dest=e.lits.unsafe_ptr(), src=p.unsafe_offset(pos), count=bn)
            e.nlit = bn
        # room for the worst case: the literals, 12 bytes per sequence at most, headers
        out.resize(unsafe_uninit_length=n0 + max(bn + bn // 8, e.nlit + 12 * e.nseq) + 1024)
        var w = e.block(p.unsafe_offset(pos), bn, out.unsafe_ptr().unsafe_offset(n0), is_last, r0, r1, r2)
        out.resize(unsafe_uninit_length=n0 + w)
        e.savings += bn - w
        pos += bn


def compress_all(data: Span[UInt8, _], level: Int) raises -> List[UInt8]:
    """One frame with content size and checksum."""
    var n = len(data)
    if n >= 1 << 31:
        raise Error("zstd: input over 2 GiB")
    var e = Enc()
    set_params(e, level, n)
    var out = List[UInt8]()
    out.reserve(n + n // 8 + 1024)
    put_header(out, e.wlog, n, True)
    e.savings = -len(out)
    var p = data.unsafe_ptr().unsafe_mut_cast[False]()
    if n == 0:
        out.append(1)
        out.append(0)
        out.append(0)
    else:
        encode_blocks(e, p, 0, n, True, out)
    var h = Xxh64()
    h.update(p, n)
    var d = Int(h.digest() & 0xFFFFFFFF)
    for k in range(4):
        out.append(UInt8((d >> (8 * k)) & 255))
    if out.capacity() > len(out) + len(out) // 4 + 4096:  # the worst-case reserve is not the caller's to hold
        var fit = List[UInt8](capacity=len(out))
        fit.extend(Span(out))
        return fit^
    return out^


struct Zenc(Movable):
    """Streaming encoder: input is copied into a window buffer (the last window of history plus room for two
    blocks), compressed block by block, and appended to `out` as each block is done; the caller takes `out`
    whenever it likes. The frame has a checksum and no content size."""

    var e: Enc
    var buf: List[UInt8]
    var blen: Int
    var bpos: Int
    var hist: Int
    var cap: Int
    var out: List[UInt8]
    var hash: Xxh64
    var started: Bool

    def __init__(out self, level: Int):
        self.e = Enc()
        set_params(self.e, level, -1)
        self.hist = 1 << self.e.wlog
        self.cap = self.hist + 2 * BLOCK
        self.buf = List[UInt8](unsafe_uninit_length=self.cap + 64)  # untouched until input arrives
        self.blen = 0
        self.bpos = 0
        self.out = List[UInt8]()
        self.hash = Xxh64()
        self.started = False

    def _blocks(mut self):
        var p = self.buf.unsafe_ptr().unsafe_mut_cast[False]().unsafe_origin_cast[ImmUnsafeUntrackedOrigin]()
        while self.blen - self.bpos >= BLOCK:
            encode_blocks(self.e, p, self.bpos, self.bpos + BLOCK, False, self.out)
            self.bpos += BLOCK

    def write(mut self, data: Span[UInt8, _]):
        if not self.started:
            put_header(self.out, self.e.wlog, -1, True)
            self.e.savings = -len(self.out)
            self.started = True
        var n = len(data)
        self.hash.update(data.unsafe_ptr().unsafe_mut_cast[False](), n)
        var i = 0
        while i < n:
            var k = min(n - i, self.cap - self.blen)
            unsafe_memcpy(dest=self.buf.unsafe_ptr().unsafe_offset(self.blen), src=data.unsafe_ptr().unsafe_offset(i).unsafe_mut_cast[False](), count=k)
            self.blen += k
            i += k
            self._blocks()
            if self.blen == self.cap:  # full: drop what is older than the window
                var shift = self.bpos - min(self.bpos, self.hist)
                var b = self.buf.unsafe_ptr()
                unsafe_memmove(dest=b, src=b.unsafe_offset(shift).unsafe_origin_cast[MutUnsafeUntrackedOrigin](), count=self.blen - shift)
                self.blen -= shift
                self.bpos -= shift
                self.e.boff += shift
                self.e.upd = max(self.e.upd - shift, 0)
                self.e.o.nupd3 = max(self.e.o.nupd3 - shift, 0)

    def finish(mut self):
        if not self.started:
            put_header(self.out, self.e.wlog, -1, True)
            self.started = True
        var p = self.buf.unsafe_ptr().unsafe_mut_cast[False]()
        if self.blen > self.bpos:
            encode_blocks(self.e, p, self.bpos, self.blen, True, self.out)
        else:
            self.out.append(1)
            self.out.append(0)
            self.out.append(0)
        var d = Int(self.hash.digest() & 0xFFFFFFFF)
        for k in range(4):
            self.out.append(UInt8((d >> (8 * k)) & 255))
