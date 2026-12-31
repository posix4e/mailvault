// For `wipetest` alone, and linked into nothing else: this process reads its own memory and says where a known secret
// is still to be found. What is asked of it, and how a search is kept honest, is at the top of lean/WipeTest.lean.
//
// A picture is taken of every page that can be read and written and holds something: the heaps of every allocator,
// every thread's stack, and the globals. The search is then made in the picture, so what the test allocates afterwards
// cannot write over what a freed block still holds. A pattern counts when `window` or more of its bytes are found in
// a row, so a copy that was partly written over, or only a beginning of a passphrase, counts too.
//
// A pattern is given XORed with a mask and is kept that way: neither the argument nor this file's own tables are ever
// a copy of the secret. Every find comes with its address, so that the copies the test knows of (its own input, a key
// in a handle that is still held) are told from the ones nobody meant to leave.
//
// What it cannot see: a block of the system's `malloc` after `free` (on this macOS a small one reads as zero with no
// wipe at all), registers, the kernel's copies, another process, and a secret that is not in consecutive bytes. Two
// things the search itself passes over: a partial copy that begins just where the secret has two zero bytes in a row
// (`table`), and a copy that lies across the end of one region of memory and the start of the next.
#include <lean/lean.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <stdlib.h>
#include <string.h>

#define NEEDLES 160
#define NEEDLE_MOST 512
#define ENTRIES (NEEDLES * 128)
#define RANGES 64
#define HITS 1024
#define CONTROLS 160
#define SHOTS 3
#define SEGS 16384

typedef struct { uint8_t masked[NEEDLE_MOST]; uint32_t n, window; uint8_t mask; } needle;
typedef struct { uint64_t from, to, head; } range;
typedef struct { uint64_t at; uint32_t needle, off, len, tag; int32_t range; } hit;
typedef struct { lean_object *o; uint64_t at; uint32_t needle, group; } control;
typedef struct { uint64_t at; size_t off, len; uint32_t tag; } seg;
typedef struct { uint8_t *bytes; size_t room, used; seg *segs; uint32_t count, ran_out; } shot;

static needle needles[NEEDLES];
static uint32_t needle_count, entry_count;
static range ranges[RANGES];
static uint32_t range_count;
static hit hits[HITS];
static uint32_t hit_count, hits_lost;
static control controls[CONTROLS];
static uint32_t control_count;
static shot shots[SHOTS];

// where each window of each pattern starts, by its first two bytes
static int32_t first[65536];
static int32_t next_entry[ENTRIES];
static struct { uint16_t needle, off; } entries[ENTRIES];

static lean_obj_res unit(void) { return lean_io_result_mk_ok(lean_box(0)); }
static lean_obj_res u32(uint32_t x) { return lean_io_result_mk_ok(lean_box_uint32(x)); }
static inline uint8_t plain(const needle *p, uint32_t i) { return p->masked[i] ^ p->mask; }

// -- patterns, and the copies the test knows of ---------------------------------------------------------------

static uint32_t needle_add(b_lean_obj_arg masked, uint8_t mask, size_t window) {
  size_t n = lean_sarray_size(masked);
  if (needle_count == NEEDLES || n > NEEDLE_MOST || window < 8 || window > n || mask == 0) return UINT32_MAX;
  if (entry_count + (n - window + 1) > ENTRIES) return UINT32_MAX;
  entry_count += (uint32_t)(n - window + 1);
  needle *p = &needles[needle_count];
  memcpy(p->masked, lean_sarray_cptr(masked), n);
  p->n = (uint32_t)n, p->window = (uint32_t)window, p->mask = mask;
  return needle_count++;
}
/// A pattern to look for: its number, or `UINT32_MAX` when it cannot be taken.
LEAN_EXPORT lean_obj_res wipe_probe_needle(b_lean_obj_arg masked, uint8_t mask, size_t window) {
  return u32(needle_add(masked, mask, window));
}
// `head` is the object the bytes are in, when Lean's allocator made it: `wipe_probe_dropped` reads its first word.
static uint32_t range_add(const void *from, size_t n, const void *head) {
  if (range_count == RANGES) return UINT32_MAX;
  ranges[range_count] = (range){(uint64_t)(uintptr_t)from, (uint64_t)(uintptr_t)from + n, (uint64_t)(uintptr_t)head};
  return range_count++;
}
/// These bytes are a copy the test knows of: a find inside them is named, not counted.
LEAN_EXPORT lean_obj_res wipe_probe_account_bytes(b_lean_obj_arg b) { return u32(range_add(lean_sarray_cptr(b), lean_sarray_size(b), b)); }
LEAN_EXPORT lean_obj_res wipe_probe_account_string(b_lean_obj_arg s) { return u32(range_add(lean_string_cstr(s), lean_string_size(s), s)); }
/// A CryptoKit key: 32 bytes outside Lean's heap, behind an external object (libs/cryptokit/native/cryptokit_lean.c).
/// `SymmetricKey` and `PrivateKey` are structures of that one field, which Lean passes as the field itself.
LEAN_EXPORT lean_obj_res wipe_probe_account_key(b_lean_obj_arg k) {
  if (!lean_is_scalar(k) && lean_is_ctor(k) && lean_ctor_num_objs(k) == 1) k = lean_ctor_get(k, 0);
  if (lean_is_scalar(k) || !lean_is_external(k)) return u32(UINT32_MAX);
  return u32(range_add(lean_get_external_data(k), 32, NULL));
}
/// The secret itself, made here from its masked form, with no other copy on the way.
LEAN_EXPORT lean_obj_res wipe_probe_bytes(b_lean_obj_arg masked, uint8_t mask) {
  size_t n = lean_sarray_size(masked);
  lean_object *o = lean_alloc_sarray(1, n, n);
  for (size_t i = 0; i < n; i++) lean_sarray_cptr(o)[i] = lean_sarray_cptr(masked)[i] ^ mask;
  return lean_io_result_mk_ok(o);
}
/// The same as text. The bytes must be plain ASCII once unmasked.
LEAN_EXPORT lean_obj_res wipe_probe_string(b_lean_obj_arg masked, uint8_t mask) {
  size_t n = lean_sarray_size(masked);
  lean_object *o = lean_alloc_string(n + 1, n + 1, n);
  char *to = (char *)lean_string_cstr(o);
  for (size_t i = 0; i < n; i++) to[i] = (char)(lean_sarray_cptr(masked)[i] ^ mask);
  to[n] = 0;
  return lean_io_result_mk_ok(o);
}
/// A secret the test was handed in the clear, masked without another copy of it being made.
LEAN_EXPORT lean_obj_res wipe_probe_masked_bytes(b_lean_obj_arg b, uint8_t mask) {
  size_t n = lean_sarray_size(b);
  lean_object *o = lean_alloc_sarray(1, n, n);
  for (size_t i = 0; i < n; i++) lean_sarray_cptr(o)[i] = lean_sarray_cptr(b)[i] ^ mask;
  return lean_io_result_mk_ok(o);
}
LEAN_EXPORT lean_obj_res wipe_probe_masked_string(b_lean_obj_arg s, uint8_t mask) {
  size_t n = lean_string_size(s) - 1;
  lean_object *o = lean_alloc_sarray(1, n, n);
  for (size_t i = 0; i < n; i++) lean_sarray_cptr(o)[i] = (uint8_t)lean_string_cstr(s)[i] ^ mask;
  return lean_io_result_mk_ok(o);
}
static void zero(void *p, size_t n) {
  volatile uint8_t *b = p;
  for (size_t i = 0; i < n; i++) b[i] = 0;
}
/// The test's own copy, overwritten where it lies when the test has done with it. Never for a value something else reads.
LEAN_EXPORT lean_obj_res wipe_probe_wipe_bytes(b_lean_obj_arg b) { zero(lean_sarray_cptr(b), lean_sarray_size(b)); return unit(); }
LEAN_EXPORT lean_obj_res wipe_probe_wipe_string(b_lean_obj_arg s) { zero((char *)lean_string_cstr(s), lean_string_size(s) - 1); return unit(); }
/// Keeps a value alive up to this call, and does nothing with it.
LEAN_EXPORT lean_obj_res wipe_probe_touch(b_lean_obj_arg a) { (void)a; return unit(); }

// -- the control: a copy the probe has to find ----------------------------------------------------------------

/// A pattern of its own in an object from Lean's allocator, of the size and kind of the copy it stands for, and held
/// until `wipe_probe_controls_free`. Being made before the operation, it cannot take a block the operation freed.
LEAN_EXPORT lean_obj_res wipe_probe_control(b_lean_obj_arg masked, uint8_t mask, size_t window, uint8_t text, uint32_t group) {
  if (control_count == CONTROLS) return u32(UINT32_MAX);
  uint32_t id = needle_add(masked, mask, window);
  if (id == UINT32_MAX) return u32(id);
  size_t n = lean_sarray_size(masked);
  lean_object *o = text ? lean_alloc_string(n + 1, n + 1, n) : lean_alloc_sarray(1, n, n);
  uint8_t *to = text ? (uint8_t *)lean_string_cstr(o) : lean_sarray_cptr(o);
  for (size_t i = 0; i < n; i++) to[i] = lean_sarray_cptr(masked)[i] ^ mask;
  if (text) to[n] = 0;
  controls[control_count++] = (control){o, (uint64_t)(uintptr_t)to, id, group};
  return u32(id);
}
/// Frees one group's objects as Lean frees any other, with no wipe. Freeing allocates nothing.
LEAN_EXPORT lean_obj_res wipe_probe_controls_free(uint32_t group) {
  for (uint32_t i = 0; i < control_count; i++)
    if (controls[i].o && controls[i].group == group) { lean_dec(controls[i].o); controls[i].o = NULL; }
  return unit();
}
/// Where the control for pattern `id` was, or 0.
LEAN_EXPORT lean_obj_res wipe_probe_control_at(uint32_t id) {
  for (uint32_t i = 0; i < control_count; i++)
    if (controls[i].needle == id) return lean_io_result_mk_ok(lean_box_uint64(controls[i].at));
  return lean_io_result_mk_ok(lean_box_uint64(0));
}
/// Before an operation, so that what it frees is still there when the picture is taken. Lean's allocator, mimalloc,
/// takes blocks from a page's list of free ones, puts freed ones on a second list, and turns to the second only when
/// the first has run out. If that happens in the middle of an operation, a second secret of the same size lands on
/// the first, and a row would say clean of a copy that was made; whether it happens hangs on the state the heap is
/// in. So for every small size the first list is made long here:
///  - blocks are taken until three quarters of what a page holds came from one page in a row, which is then the
///    page in use. An operation may so allocate that many blocks of a size, less a few, before the run is out;
///  - that run is given back, but for one block, which keeps the page;
///  - blocks are taken again until the first of the run comes back: the allocator has then turned to the second
///    list, and the run is what it hands out next.
/// Everything else taken on the way is kept until the next time, so that no other page comes into use.
///
/// It is done for blocks of 16 to 512 bytes and for no others: a bigger block that an operation frees may be handed
/// out again unseen.
///
/// The allocator rounds a size up to one of its own: 264 to 320 bytes are all blocks of 320 to it. Such sizes share a
/// page and its lists, and each one's run takes over what is left of the run before. What an operation draws on is
/// the run of the biggest of them, and that one's mark is the one that tells. The mark of a smaller one may be met
/// sooner, which fails the check early and never late, or may never be met.
///
/// All of this leans on how one allocator happens to work, so these are checked and not taken on trust:
///  - here, for every size: a block that is freed is not the next one handed out; the run was as long as was asked;
///    and the allocator came back to the run's first block. If it never does, the marked block is never handed out,
///    its mark stays for ever, and the check at the picture could not fail. The answer is the number of sizes that
///    failed each of the three (`settled`), and anything but 0 means the two lists are no longer what this was
///    written for;
///  - at every picture: the last block of each run still holds the mark it was given before it was freed
///    (`ran_out`). A block that is handed out is written to, so a mark that is still there says the run never ran
///    out, and so that nothing the operation freed was handed out again before the picture.
enum { SPACERS = 1 << 17, SIZES = 512 / 8 + 1 };
static uint64_t *marked[SIZES];
static uint64_t mark_of(const uint64_t *block) { return 0x6d61726b65643a29u ^ (uint64_t)(uintptr_t)block; }
// The sizes whose run ran out since the heap was settled, or `UINT32_MAX` when it was not settled at all.
static uint32_t ran_out(void) {
  uint32_t gone = 0, any = 0;
  for (unsigned i = 0; i < SIZES; i++)
    if (marked[i]) any = 1, gone += marked[i][1] != mark_of(marked[i]);
  return any ? gone : UINT32_MAX;
}
static lean_object *spacers[SPACERS];
static uint32_t spacer_count;
static void spacer(lean_object *o) {
  if (spacer_count < SPACERS) spacers[spacer_count++] = o; else lean_free_small_object(o);
}
// What `wipe_probe_settle_heap` answers: a count of sizes in each byte. There are 63 sizes, so each fits.
static uint32_t settled(uint32_t at_once, uint32_t short_run, uint32_t not_back) {
  return at_once | short_run << 8 | not_back << 16;
}
LEAN_EXPORT lean_obj_res wipe_probe_settle_heap(lean_obj_arg unused) {
  (void)unused;
  enum { MOST = 16384 };
  static lean_object *held[MOST];
  uint32_t at_once = 0, short_run = 0, not_back = 0;
  while (spacer_count) lean_free_small_object(spacers[--spacer_count]);
  for (unsigned size = 16; size <= 512; size += 8) {
    // Three quarters of what a page of 64 KB would hold at this size: 3072 blocks of 16 bytes, 96 of 512. The
    // allocator rounds some sizes up, so this is up to nine tenths of what a page does hold. A new page still gives
    // that many in a row, and `short_run` says so if one day it does not.
    unsigned enough = 65536 / size * 3 / 4, run = 0, n = 0;
    while (n < MOST && run < enough) {
      held[n] = lean_alloc_small_object(size);
      run = n && (uintptr_t)held[n] >> 16 == (uintptr_t)held[n - 1] >> 16 ? run + 1 : 1;
      n++;
    }
    if (run < enough) short_run++;
    unsigned start = n - run;
    for (unsigned i = 0; i < start; i++) spacer(held[i]);
    spacer(held[n - 1]);
    lean_object *first = held[start];
    // the run is handed out from `first` on, and this block last of all
    marked[size / 8] = (uint64_t *)held[n - 2];
    marked[size / 8][1] = mark_of(marked[size / 8]);
    for (unsigned i = n - 1; i-- > start;) lean_free_small_object(held[i]);
    int back = 0;
    for (unsigned i = 0; i < MOST && !back; i++) {
      lean_object *o = lean_alloc_small_object(size);
      spacer(o);
      back = o == first;
    }
    if (!back) not_back++;
    lean_object *freed = lean_alloc_small_object(size);
    lean_free_small_object(freed);
    lean_object *then = lean_alloc_small_object(size);
    spacer(then);
    if (then == freed) at_once++;
  }
  return u32(settled(at_once, short_run, not_back));
}
/// For trying the test on another heap: `n` objects of sizes drawn from `seed`, of which every other one stays.
LEAN_EXPORT lean_obj_res wipe_probe_shake(uint64_t seed, uint32_t n) {
  for (uint32_t i = 0; i < n; i++) {
    seed = seed * 6364136223846793005u + 1442695040888963407u;
    lean_object *o = lean_alloc_small_object(16 + 8 * (unsigned)((seed >> 40) % 60));
    if ((seed >> 33) & 1) lean_free_small_object(o);
  }
  return unit();
}
/// The system allocator's way, as Swift's `Data` goes: made, filled and freed with no wipe. The test only reports
/// whether this is seen afterwards.
LEAN_EXPORT lean_obj_res wipe_probe_malloc_free(b_lean_obj_arg masked, uint8_t mask) {
  size_t n = lean_sarray_size(masked);
  uint8_t *volatile b = malloc(n);
  if (!b) return unit();
  for (size_t i = 0; i < n; i++) b[i] = lean_sarray_cptr(masked)[i] ^ mask;
  free(b);
  return unit();
}

// -- the picture ----------------------------------------------------------------------------------------------

static void shot_drop(shot *s) {
  if (s->bytes) { zero(s->bytes, s->used); mach_vm_deallocate(mach_task_self(), (mach_vm_address_t)(uintptr_t)s->bytes, s->room); }
  if (s->segs) mach_vm_deallocate(mach_task_self(), (mach_vm_address_t)(uintptr_t)s->segs, SEGS * sizeof(seg));
  *s = (shot){0};
}
static int own(mach_vm_address_t at) {
  for (int i = 0; i < SHOTS; i++) {
    if (shots[i].bytes && at >= (uintptr_t)shots[i].bytes && at < (uintptr_t)shots[i].bytes + shots[i].room) return 1;
    if (shots[i].segs && at >= (uintptr_t)shots[i].segs && at < (uintptr_t)shots[i].segs + SEGS * sizeof(seg)) return 1;
  }
  return 0;
}
// Every run of pages that can be read and written and holds something. With `into`, copied there; without, only
// measured. The answer is the bytes there are, and with them every byte of a region that could not be asked about.
static size_t walk(shot *into) {
  static int kinds[1024];
  size_t total = 0;
  mach_vm_address_t at = 0;
  mach_vm_size_t size = 0;
  natural_t depth = 0;
  for (;;) {
    vm_region_submap_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
    if (mach_vm_region_recurse(mach_task_self(), &at, &size, &depth, (vm_region_recurse_info_t)&info, &count) != KERN_SUCCESS) break;
    if (info.is_submap) { depth++; continue; }
    if ((info.protection & (VM_PROT_READ | VM_PROT_WRITE)) == (VM_PROT_READ | VM_PROT_WRITE) && !own(at)) {
      mach_vm_address_t run = 0;
      mach_vm_size_t run_size = 0;
      const mach_vm_size_t most = sizeof kinds / sizeof *kinds;
      // one step past the region's end, so that its last run is closed
      for (mach_vm_address_t page = at; page <= at + size; page += most * vm_page_size) {
        mach_vm_size_t pages = (at + size - page) / vm_page_size, last = pages <= most;
        if (pages > most) pages = most;
        const mach_vm_size_t asked = pages;
        if (pages && mach_vm_page_range_query(mach_task_self(), page, pages * vm_page_size, (mach_vm_address_t)(uintptr_t)kinds, &pages) != KERN_SUCCESS)
          pages = 0;
        if (pages < asked) {
          // The system would not say what the rest of this region holds. It is counted and not copied, so the
          // picture comes out short and `wipe_probe_snapshot` refuses it. The run that is open ends before `page`,
          // and is closed and counted below as any other.
          total += at + size - (page + pages * vm_page_size);
          last = 1;
        }
        for (mach_vm_size_t i = 0; i < pages + last; i++) {
          int holds = i < pages && (kinds[i] & (VM_PAGE_QUERY_PAGE_PRESENT | VM_PAGE_QUERY_PAGE_PAGED_OUT));
          mach_vm_address_t here = page + i * vm_page_size;
          if (holds && run_size && run + run_size == here) { run_size += vm_page_size; continue; }
          if (run_size) {
            if (into && into->count < SEGS && into->used + run_size <= into->room) {
              mach_vm_size_t got = 0;
              if (mach_vm_read_overwrite(mach_task_self(), run, run_size, (mach_vm_address_t)(uintptr_t)(into->bytes + into->used), &got) == KERN_SUCCESS && got) {
                into->segs[into->count++] = (seg){run, into->used, got, info.user_tag};
                into->used += got;
              }
            }
            total += run_size;
            run_size = 0;
          }
          if (holds) run = here, run_size = vm_page_size;
        }
        if (last) break;
      }
    }
    at += size;
  }
  return total;
}
/// Takes picture `slot`. Kilobytes taken, or 0 when it could not be done.
LEAN_EXPORT lean_obj_res wipe_probe_snapshot(uint32_t slot) {
  if (slot >= SHOTS) return u32(0);
  shot *s = &shots[slot];
  shot_drop(s);
  // room for what the taking itself brings in
  size_t room = walk(NULL) + (16u << 20);
  mach_vm_address_t bytes = 0, segs = 0;
  if (mach_vm_allocate(mach_task_self(), &bytes, room, VM_FLAGS_ANYWHERE) != KERN_SUCCESS) return u32(0);
  if (mach_vm_allocate(mach_task_self(), &segs, SEGS * sizeof(seg), VM_FLAGS_ANYWHERE) != KERN_SUCCESS) {
    mach_vm_deallocate(mach_task_self(), bytes, room);
    return u32(0);
  }
  // read before anything else: taking the picture allocates nothing in Lean's heap, and this keeps it plain
  uint32_t out = ran_out();
  *s = (shot){(uint8_t *)(uintptr_t)bytes, room, 0, (seg *)(uintptr_t)segs, 0, out};
  size_t there = walk(s);
  // a picture that left something out proves nothing
  if (s->count == SEGS || s->used < there) { shot_drop(s); return u32(0); }
  return u32((uint32_t)(s->used >> 10));
}
/// The sizes of which the operation took every free block made ready for it, by the time picture `slot` was taken:
/// 0 when the heap did what `wipe_probe_settle_heap` is for, `UINT32_MAX` when there is no picture or it was not settled.
LEAN_EXPORT lean_obj_res wipe_probe_ran_out(uint32_t slot) {
  return u32(slot < SHOTS && shots[slot].bytes ? shots[slot].ran_out : UINT32_MAX);
}
static const uint8_t *seen(const shot *s, uint64_t at, size_t n) {
  for (uint32_t g = 0; g < s->count; g++)
    if (at >= s->segs[g].at && at + n <= s->segs[g].at + s->segs[g].len) return s->bytes + s->segs[g].off + (at - s->segs[g].at);
  return NULL;
}
/// Whether the object an accounted copy was in had been freed between pictures 0 and 1. A live object's first word is
/// its count of references and then its size and kind; a freed block's is the allocator's link to the next one, an
/// address or nothing. 1 when the half that says size and kind is no longer the same; 0 when it is, so the object is
/// still alive, whatever its count has become; 2 when that cannot be read.
LEAN_EXPORT lean_obj_res wipe_probe_dropped(uint32_t r) {
  if (r >= range_count || !ranges[r].head || !shots[0].bytes || !shots[1].bytes) return u32(2);
  const uint8_t *held = seen(&shots[0], ranges[r].head, 8), *after = seen(&shots[1], ranges[r].head, 8);
  if (!held || !after) return u32(2);
  return u32(memcmp(held + 4, after + 4, 4) != 0);
}
LEAN_EXPORT lean_obj_res wipe_probe_snapshot_drop(uint32_t slot) {
  if (slot < SHOTS) shot_drop(&shots[slot]);
  return unit();
}

// -- the search -----------------------------------------------------------------------------------------------

static void table(void) {
  memset(first, 0xff, sizeof first);
  int32_t made = 0;
  for (uint32_t j = 0; j < needle_count; j++) {
    const needle *p = &needles[j];
    for (uint32_t off = 0; off + p->window <= p->n && made < ENTRIES; off++) {
      uint32_t key = plain(p, off) | (uint32_t)plain(p, off + 1) << 8;
      // Memory is mostly zeros, and a window that starts with two of them would be tried at every one. Left out: a
      // copy is still found from the window before it, unless the copy itself starts at just such a place.
      if (key == 0 && off > 0) continue;
      entries[made].needle = (uint16_t)j, entries[made].off = (uint16_t)off;
      next_entry[made] = first[key];
      first[key] = made++;
    }
  }
}
/// Searches picture `slot` for every pattern. With `scrub`, each find outside the accounted copies is then overwritten
/// where it lies in the live process, if it is still there: this is how the test clears what its own preparation left,
/// before anything is measured. The answer is the number of finds, to be read with `wipe_probe_hit`.
LEAN_EXPORT lean_obj_res wipe_probe_scan(uint32_t slot, uint8_t scrub) {
  hit_count = 0, hits_lost = 0;
  if (slot >= SHOTS || !shots[slot].bytes) return u32(UINT32_MAX);
  const shot *s = &shots[slot];
  table();
  for (uint32_t g = 0; g < s->count; g++) {
    const uint8_t *base = s->bytes + s->segs[g].off, *end = base + s->segs[g].len;
    for (const uint8_t *q = base; q + 1 < end; q++) {
      for (int32_t e = first[q[0] | (uint32_t)q[1] << 8]; e >= 0; e = next_entry[e]) {
        const needle *p = &needles[entries[e].needle];
        uint32_t off = entries[e].off, i = 2;
        if ((size_t)(end - q) < p->window) continue;
        while (i < p->window && q[i] == plain(p, off + i)) i++;
        if (i < p->window) continue;
        // the same run was met one byte earlier
        if (off > 0 && q > base && q[-1] == plain(p, off - 1)) continue;
        while (off + i < p->n && q + i < end && q[i] == plain(p, off + i)) i++;
        if (hit_count == HITS) { hits_lost++; continue; }
        uint64_t at = s->segs[g].at + (uint64_t)(q - base);
        int32_t in = -1;
        for (uint32_t r = 0; r < range_count; r++)
          if (at >= ranges[r].from && at + i <= ranges[r].to) in = (int32_t)r;
        hits[hit_count++] = (hit){at, entries[e].needle, off, i, s->segs[g].tag, in};
      }
    }
  }
  if (scrub)
    for (uint32_t h = 0; h < hit_count; h++) {
      if (hits[h].range >= 0) continue;
      const needle *p = &needles[hits[h].needle];
      uint8_t *live = (uint8_t *)(uintptr_t)hits[h].at;
      uint32_t i = 0;
      while (i < hits[h].len && live[i] == plain(p, hits[h].off + i)) i++;
      if (i == hits[h].len) zero(live, i);
    }
  return u32(hits_lost ? UINT32_MAX : hit_count);
}
/// One find: 0 its pattern, 1 its address, 2 where in the pattern it starts, 3 how many bytes, 4 the accounted copy
/// it lies in plus one (0: in none), 5 the kind of memory, as the system tags it.
LEAN_EXPORT lean_obj_res wipe_probe_hit(uint32_t i, uint8_t field) {
  uint64_t x = 0;
  if (i < hit_count) {
    const hit *h = &hits[i];
    x = field == 0 ? h->needle : field == 1 ? h->at : field == 2 ? h->off : field == 3 ? h->len : field == 4 ? (uint64_t)(h->range + 1) : h->tag;
  }
  return lean_io_result_mk_ok(lean_box_uint64(x));
}
/// Forgets every pattern, accounted copy, control and picture, for the next operation.
LEAN_EXPORT lean_obj_res wipe_probe_reset(lean_obj_arg unused) {
  (void)unused;
  for (uint32_t i = 0; i < control_count; i++)
    if (controls[i].o) lean_dec(controls[i].o);
  for (int i = 0; i < SHOTS; i++) shot_drop(&shots[i]);
  while (spacer_count) lean_free_small_object(spacers[--spacer_count]);
  memset(marked, 0, sizeof marked);
  needle_count = entry_count = range_count = hit_count = hits_lost = control_count = 0;
  return unit();
}
