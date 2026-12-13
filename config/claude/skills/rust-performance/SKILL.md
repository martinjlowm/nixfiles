---
name: rust-performance
description: Find and remove the hidden CPU cost in Rust code on a hot path, such as heap allocations, copies of large values, repeated hashing, idle cores and the wrong container operation. Use when writing or changing Rust that runs per request, per row or per item of unbounded input, when a profile or trace names a Rust function as slow, and when reviewing such a change.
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
| `ptr::copy` under `Vec::remove` or `Vec::insert` | elements that shift | 5 |
| one busy core while the others sit idle | sequential work that has no dependency | 4 |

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
- Look up a value once before a loop when the key does not change in the loop.
- Sort or index once. Do not search a list per item when a sorted list or a map gives the
  answer in one step.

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

## Report the change

State each rule you applied, the cost it removes, and the figures before and after. If a
rule changes the order of output, such as `swap_remove`, say so, and name the caller that
does not depend on the order.
