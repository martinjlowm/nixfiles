---
name: rust-performance
description: Find and remove the hidden CPU cost in Rust code on a hot path, such as heap allocations, copies of large values, repeated hashing, idle cores, the wrong container operation, a system call per small write and a sort of more than the caller reads. Use when writing or changing Rust that runs per request, per row or per item of unbounded input, when a profile or trace names a Rust function as slow, and when reviewing such a change.
---

# Rust performance

Each rule below removes work that the source text hides. A rule applies only on a hot path.
A hot path runs per request, per row or per item of input with no fixed bound. Code that runs
once at startup or on a small fixed input is not a hot path. Leave it as the clearest code.

## Find the cost before you change code

1. Get evidence of where the time goes: a CPU profile, a dial9 trace, or a benchmark.
2. Read the leaf frames. They name the hidden work.

| Leaf frame | Hidden work | Rules |
| --- | --- | --- |
| `__memcpy*`, `Vec::spec_extend`, `RawVec*::finish_grow`, `reserve` | a `Vec` that grows, or large values that move | 1, 2 |
| `malloc`, `free`, `String::clone`, `to_owned`, `to_string` | an allocation per item | 1 |
| `Hash::hash`, `HashMap::get`, `contains_key` | a key hashed more than once | 3 |
| a constructor under `or_insert`, `unwrap_or` or `ok_or` | a value built and then dropped | 3 |
| `<[T]>::contains` or `PartialEq::eq` over a sorted slice | a linear scan where a binary search does | 3 |
| `ptr::copy` under `Vec::remove` or `Vec::insert` | elements that shift | 5 |
| one busy core while the others sit idle | sequential work that has no dependency | 4 |
| `write`, `__write_nocancel`, `<File as Write>::write` | one system call per small write | 6 |
| a key function, such as `to_lowercase`, under `sort_by` | a sort key computed again per comparison | 7 |
| `slice::sort*` where the caller reads only the first items | a full sort for a top-k answer | 7 |

3. Write a benchmark of the function with input of production size before the change.
   Run the same benchmark after the change. Report both figures.
4. If you have no profile and no benchmark, do not claim a speedup. Say that the change
   removes a named cost, and that the cost is not measured.

## Rules

### 1. Do not allocate per item

- Borrow in the loop. Use `&str` and `&[T]` keys and values that point into data you already
  hold. A `HashMap<&str, u64>` over the lines of a buffer allocates once per growth of the
  map, not once per line.
- Convert to owned values only at the boundary. If the function returns 10 owned results,
  allocate 10, not one per input item.
- Remove a `.clone()`, `.to_string()` or `.to_owned()` whose result only feeds a lookup or a
  comparison.
- Remove a `.collect()` whose `Vec` only feeds another iterator. Chain the iterators.
- If many items share one large value, share it with `Arc<T>` or a reference. Do not clone it
  into each item.
- If you build many short collections and most hold at most N items, store them inline with
  `smallvec::SmallVec<[T; N]>`. Up to N items, it does not allocate. Past N, it moves the
  items to the heap like a `Vec`.
- Keep N small. Each inline slot adds `size_of::<T>()` to the value, and rule 2 says what a
  large value costs. `SmallVec` is a new dependency, so keep it only if a benchmark shows a gain.

### 2. Size and fill a `Vec` once

- If you know the length or a bound, use `Vec::with_capacity(n)` or `reserve(n)`.
- Do not return a new `Vec` from a function that a loop calls per item, only to `extend` a
  larger `Vec` with it. Each call allocates, and `extend` copies every element again. Pass
  `&mut Vec<T>` and push into it, or return an iterator.
- Check the size of an element that moves often with `std::mem::size_of::<T>()`. Each push,
  growth and `extend` copies the full size. If the element holds a large, rarely read part,
  put that part behind a `Box` or an `Arc`.

### 3. Do not repeat a lookup

- Use the entry API: `*counts.entry(key).or_insert(0) += 1`. The sequence `contains_key`,
  then `insert`, then `get_mut` hashes the key three times.
- Build a value only when the map needs it. `or_insert(build(id))` calls `build` on every
  call, also when the key exists. Use `or_insert_with(|| build(id))`.
- The same applies to `unwrap_or` against `unwrap_or_else`, and `ok_or` against `ok_or_else`.
  Clippy's `or_fun_call` lint finds these calls. The lint is in the `nursery` group, so it
  runs only if you enable it.
- Look up a value once before a loop when the key does not change in the loop.
- Sort or index once. Do not search a list per item when a sorted list or a map gives the
  answer in one step.
- If a slice is sorted, search it with `binary_search(&x).is_ok()`, not `contains(&x)`.
  `binary_search` is O(log n), and `contains` is O(n). Use `partition_point` for a bound.
- `binary_search` on an unsorted slice returns a wrong answer without an error. State the
  order where the code relies on it: `debug_assert!(ids.is_sorted())`.

### 4. Use every core for independent work

- If items do not depend on each other, write the loop as an iterator chain first:
  `iter().fold(..)` or `map(..).sum()`.
- Then change `iter()` to rayon's `par_iter()`, or `lines()` to `par_lines()`. Give each
  thread its own accumulator with `fold`, and merge the accumulators with `reduce`. A shared
  `Mutex` around one accumulator makes the threads wait on each other.
- Parallel work costs a split, a merge and a wake of the pool. If the input is small, measure
  that the parallel version is faster before you keep it.
- In async code, run rayon work as the `tokio-async` skill says. Never call a rayon
  operation that blocks directly in an async task.

### 5. Choose the container operation by its cost

- `Vec::remove(i)` and `Vec::insert(i, x)` shift every element after `i`. That is O(n) per
  call, and O(n²) in a loop.
- If order does not matter, use `swap_remove(i)`. It is O(1).
- To remove every item that fails a test, use `retain(|x| keep(x))`. It is one O(n) pass and
  keeps the order. Prefer it to a loop of `remove` or `swap_remove` calls.
- If you remove from the front often, use `VecDeque`.

### 6. Batch small writes and reads

- A `File`, a `TcpStream` and a `UnixStream` do not buffer. Each `write`, `write_all` or
  `writeln!` on one of them is one system call.
- Wrap the handle in `BufWriter::new(file)` once, outside the loop, and write to the
  `BufWriter`. For many small reads, use `BufReader` in the same way.
- Call `flush()` after the last write and return its error. `BufWriter` flushes on drop, but
  the drop ignores a failed write.
- `tokio::io::BufWriter` does not flush on drop. Call `flush().await` after the last write, or
  the buffered bytes are lost.
- For many lines to stdout, lock it once with `stdout().lock()` and wrap the lock in a
  `BufWriter`. Stdout flushes at each newline.

### 7. Sort only as much as the caller reads

- If the sort key costs work to compute, such as `to_lowercase()`, use `sort_by_cached_key`.
  It computes each key once, not once per comparison.
- `sort_by_cached_key` allocates a buffer for the keys. If the key is a field or a cheap copy,
  `sort_by_key` is faster.
- If the caller reads only the first k items, partition, then sort the k items. If
  `k < v.len()`, call `v.select_nth_unstable_by(k, cmp)`, then `v[..k].sort_by(cmp)`.
  That is O(n) on average and O(k log k), not O(n log n).
- `select_nth_unstable_by` changes the order of the items after k. Name the caller that
  does not depend on that order. For one item, use `iter().max_by(..)` or `min_by(..)`.
- If equal items need not keep their input order, use `sort_unstable` or `sort_unstable_by`.
  It does not allocate and is usually faster than `sort`.

## Report the change

State each rule you applied, the cost it removes, and the figures before and after. If a
rule changes the order of output, such as `swap_remove`, say so, and name the caller that
does not depend on the order.
