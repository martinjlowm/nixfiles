---
name: tokio-async
description: Write and review async Rust on Tokio. Covers lazy futures, the choice between await, join, select and spawn, cancellation safety, and where CPU-bound or blocking work runs. Use when writing or changing async Rust, when a trace shows a long poll or a blocked worker, and when reviewing such a change.
---

# Async Rust on Tokio

The facts below are from tokio 1.54 and Alice Ryhl's article
[Async: What is blocking?](https://ryhl.io/blog/async-what-is-blocking/). If the repository
pins another tokio version, read that version's docs before you cite a fact.

## Futures, tasks and the runtime

- A future does nothing until something polls it. Calling an `async fn` only builds the
  future. A future you build and never await or spawn never runs.
- A task is a future that the runtime owns and polls. `tokio::spawn` makes a task.
- A worker thread runs one poll at a time. A poll ends only at an `.await` that is not
  ready. Code between two `.await` points holds the worker for its full duration.

## Choose how futures run

| You need | Use | Runs on |
| --- | --- | --- |
| the result before the next step | `fut.await` | the current task |
| the results of independent futures | `tokio::join!` or `try_join!` | the current task, interleaved |
| the first result of several futures, and drop the others | `tokio::select!` or `tokio::time::timeout` | the current task |
| work that runs on another worker thread, or outlives the caller | `tokio::spawn`, or `JoinSet` for a group | a new task |

- Two independent `.await` calls in sequence wait for the sum of their times. `join!` waits
  for the longest one. If neither call needs the result of the other, use `join!`.
- `join!` and `select!` interleave futures on one task. They do not run on two threads. If
  the futures are CPU-bound, `join!` does not make them faster. Spawn tasks for that.
- A spawned task whose `JoinHandle` nobody awaits is fire and forget. Its error and its
  panic go nowhere. Use fire and forget only for best-effort work, and log the error inside
  the task. If the caller needs to know the work finished, keep the handle or use a
  `JoinSet`.
- When you drop a `JoinHandle`, the task continues to run. Call `abort()` to stop it.

## Cancellation safety

`select!` and `timeout` drop every future that does not finish first. A dropped future stops
at its last `.await`. tokio defines a future as cancel safe if you can drop it and create it
again with no effect.

- Cancel safe: `mpsc::Receiver::recv`, `broadcast::Receiver::recv`, `watch::Receiver::changed`,
  `TcpListener::accept`, `AsyncReadExt::read`, `AsyncWriteExt::write`, `StreamExt::next`.
- Not cancel safe, can lose data: `read_exact`, `read_to_end`, `read_to_string`,
  `write_all`.
- Not cancel safe, loses its place in the queue: `Mutex::lock`, `RwLock::read`,
  `RwLock::write`, `Semaphore::acquire`, `Notify::notified`.
- A future that does several steps of external work, such as two writes or a write and a
  database update, is not cancel safe unless each step is idempotent.

If a future that is not cancel safe can lose a race:

1. Create the future once, outside the loop, pin it with `tokio::pin!`, and poll it by
   `&mut` in each turn of the loop. The future then continues where it stopped.
2. Or move the work into its own task with `tokio::spawn`. Dropping a `JoinHandle` does not
   cancel the task.
3. Or treat the resource as broken after a cancel. For example, shut down a stream after a
   write times out, and do not use it again.

## Blocking and CPU-bound work

Keep the time between two `.await` points under about 10 to 100 microseconds. Longer work
blocks the worker. Examples are a decode of a large payload, a sort of a large list, a
compression, or a synchronous file or network call.

| Work | Where it runs |
| --- | --- |
| a synchronous I/O call that waits, such as `std::fs` or a blocking client | `tokio::task::spawn_blocking` |
| CPU-bound computation | rayon: `rayon::spawn` with a `tokio::sync::oneshot` channel for the result |
| CPU-bound work that runs for the life of the process | a dedicated `std::thread` |
| a whole subsystem of CPU-heavy queries | a separate runtime, which costs its own clients and pools |

- The `spawn_blocking` pool has a very large thread limit. tokio's docs say to limit
  CPU-bound jobs on it with a semaphore, and name rayon as a better fit.
- You cannot abort a `spawn_blocking` task after it starts. `abort()` has no effect on it.
- `block_in_place` panics on a `current_thread` runtime. It also pauses the rest of the
  current task, including the other branches of a `join!`.
- Move only the CPU-bound part. If a future does I/O and then decodes, await the I/O on the
  runtime, then send the bytes to rayon. Do not move the I/O with it.
- A long computation that you cannot move can yield with `tokio::task::yield_now().await`
  between chunks.

## Measure before you move work

A long poll is a finding only if it delays other work. Tokio's work stealing moves queued
tasks from a busy worker to a free one, so a long poll on one worker can cost the other
requests nothing.

1. In a dial9 trace, find the polls over the 10 to 100 microsecond budget and the tasks
   they belong to. The `dial9-*` skills give the queries.
2. Compare the latency of requests that overlap a long poll with requests that do not. If
   the two match, the long poll costs only its own request.
3. If the long poll costs only its own request, make that work cheaper with the
   `rust-performance` skill. Moving it to another thread does not make it cheaper.
4. Move work off the runtime only when the overlap latency is worse, or when every worker
   can be busy at once, such as a runtime with 2 workers under load.
5. Record a trace before and after the change, and report both.
