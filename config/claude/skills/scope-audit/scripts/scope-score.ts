#!/usr/bin/env node
// Scores whether a diff solves one problem and how the functions it touches
// are composed, with Jev. Usage and the reasoning that follows a run are in
// ../SKILL.md.
//
//   node scope-score.ts [--base <ref>] [--diff <file>] [--repo <dir>] [--body <file>] [--concerns <json>] [--text] [--check]
//   node scope-score.ts --calibrate <labelled.json>
//
// Node strips the types itself, so this runs from the store with no build step.
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { parseArgs } from 'node:util';

import {
  addedExemptions,
  type ConcernOrder,
  concernOrder,
  DEFAULT_THRESHOLDS,
  EVIDENCE_TRIGGERS,
  type EvidenceKind,
  type EvidenceTrigger,
  evidenceOwed,
  type FileDiff,
  type FunctionUnit,
  functionsTouched,
  type HunkAction,
  type HunkFinding,
  type HunkSignals,
  hunkFinding,
  isGenerated,
  itemEvidence,
  layersDefined,
  MOVING_PARTS,
  type MovingPart,
  mechanicalLines,
  type Occurrence,
  parseDiff,
  type ScopeVerdict,
  scopeVerdict,
  snrOf,
  type UnitAction,
  type UnitSignals,
  unitVerdict,
} from './scope.ts';

const JEV_URL = 'https://api.typesafe.ai/v1/systemone';
const CONCURRENCY = 6;
const MAX_ATTEMPTS = 5;
const FILE_DIFF_CHARS_MAX = 8000;
const FUNCTION_CHARS_MAX = 6000;
const UNITS_MAX = 60;
const NEIGHBOURS_MAX = 8;
// A file this large is assigned hunk by hunk, so two concerns sharing it come apart.
const HUNK_PIECES_LINES_MIN = 120;

// The largest hunks are judged first, and the report says how many were left out.
const HUNKS_MAX = 150;
const DESCRIPTION_CHARS_MAX = 4000;
const LAYER_NAMES_MAX = 200;

const PART_QUESTIONS: Record<MovingPart, { type: 'noul'; instructions: string }> = {
  dependency: {
    type: 'noul',
    instructions:
      'Does `diff` add a third-party dependency: a package, crate, flake input or external tool that the repository did not use before?',
  },
  option: {
    type: 'noul',
    instructions:
      'Does `diff` add a configuration option, feature flag, environment variable or parameter that selects between behaviours?',
  },
  abstraction: {
    type: 'noul',
    instructions:
      'Does `diff` add a new abstraction or layer that other code must go through: a trait, interface, base class, wrapper type or generic helper?',
  },
  state: {
    type: 'noul',
    instructions:
      'Does `diff` add new persistent or shared state: a table, column, stored file, cache, queue, global, or a field that several components read and write?',
  },
  externalCall: {
    type: 'noul',
    instructions:
      'Does `diff` add a new service, a new deployed resource, or a call to a system outside the process, such as a network request, a cloud API call or a subprocess?',
  },
};

const PART_LABELS: Record<MovingPart, string> = {
  dependency: 'new dependency',
  option: 'new option',
  abstraction: 'new abstraction',
  state: 'new state',
  externalCall: 'new external call',
};

const ACTION_CRITERIA: Record<'keep' | 'split' | 'revert' | 'hardcode', string> = {
  keep: 'The goal that `description` states needs this change: the fix or feature itself, a test or fixture that checks it, documentation of it, or wiring it cannot work without.',
  split:
    'A useful change that serves a different goal than `description` states: an unrelated fix, a refactor, a rename, a dependency bump or a second feature.',
  revert:
    'Churn that changes no behaviour and that `description` does not ask for: formatting, whitespace, reordering, a reworded comment or a leftover debug line.',
  hardcode:
    'Serves the stated goal, and adds an option, flag or parameter that nothing in `diff` sets to a second value, so a constant would do.',
};
const INLINE_CRITERION =
  'Serves the stated goal, and adds an item listed in `single_use_items`, a layer the repository uses in one place, so its code could sit at that place.';
const REUSE_CRITERION =
  'Adds a second copy of an item that `existing_items` shows the repository already defines at the path shown, where the change could use the existing one.';

type HunkState = {
  description: string;
  file: string;
  diff: string;
  single_use_items?: string[];
  existing_items?: string[];
};

const TRIGGER_QUESTIONS: Record<
  EvidenceTrigger,
  { type: 'noul'; instructions: string; criteria?: { true: string; false: string } }
> = {
  behaviour: {
    type: 'noul',
    instructions:
      'Does `diff` change what the code does when it runs, as opposed to a change to comments, documentation, formatting, names or types alone?',
  },
  performance: {
    type: 'noul',
    instructions:
      'Is the purpose of `diff` to change speed, memory use or cost, or does `diff` add work to a path that runs for every request, row or message?',
    criteria: {
      true: 'A cache, a batch, an index, a pool, a buffer size, a concurrency limit, a faster algorithm, or a new query, loop, allocation or lock on a hot path.',
      false: 'A feature, a fix, configuration, infrastructure or wiring whose speed nobody would measure.',
    },
  },
  outsideInput: {
    type: 'noul',
    instructions:
      'Does `diff` add or change hand-written code that parses, decodes or validates bytes or text from outside the process, such as a request body, a file, a queue message or user input?',
    criteria: {
      true: 'A tokenizer, a decoder, a format reader, length or offset arithmetic on outside bytes, or a manual walk over a parsed document.',
      false:
        'The input goes to a library or a derived deserializer and the code uses the typed result, or the input is configuration that the operator controls.',
    },
  },
  userVisible: {
    type: 'noul',
    instructions:
      'Does `diff` change what a person sees or does in a user interface: a page, a component, a style, the copy or an interaction?',
  },
  operational: {
    type: 'noul',
    instructions:
      'Does `diff` change how a system is built, deployed, configured or started: infrastructure, a CI workflow, a build or Nix expression, a container image, a script or a service start?',
  },
};

const EVIDENCE_LABELS: Record<EvidenceKind, string> = {
  test: 'a test that fails without the change and passes with it',
  benchmark: 'benchmark figures before and after, with the command',
  runtimeTrace: 'a dial9 trace before and after, with the red flag scan of each',
  fuzz: 'a fuzz or property test run, with its duration and what it found',
  userStory: 'the story in the description, walked in the running system',
  screenshot: 'screenshots before and after',
  log: 'the command and its output from a real run',
};

const DESCRIPTION_QUESTIONS = {
  describesUserStory: {
    type: 'noul',
    instructions:
      'Does `description` state a behaviour that a user or an operator can perform or observe in the running system?',
    criteria: {
      true: 'A user can now do something, sees something different, or no longer meets a failure. An operator runs a command or a deployment that behaves differently.',
      false:
        'A change that nobody can observe from outside the code: a refactor, a rename, a dependency bump, documentation or a test.',
    },
  },
  multipleProblems: {
    type: 'noul',
    instructions:
      'Does `description` set out to solve more than one problem, where a reviewer could accept the fix for one and reject the fix for another?',
    criteria: {
      true: 'Two or more distinct problems, such as a bug fix plus a refactor, a new feature plus an unrelated cleanup, or a fix plus the tooling built to measure it.',
      false:
        'One problem. Several bullets that each describe a part of the same fix, or a mechanical change carried through many files, still count as one.',
    },
  },
} as const;

const UNIT_QUESTIONS = {
  severalJobs: {
    type: 'noul',
    instructions:
      'Does `function` interleave two or more separate responsibilities that each deserve their own name, so a reader has to track both at once?',
    criteria: {
      true: 'Bookkeeping or accounting woven through the main work, coordination logic mixed with the computation it coordinates, or a parse followed by an unrelated write.',
      false:
        'One responsibility. Guard clauses, early returns, a lookup followed by its use, converting an input and acting on it, logging around the work, or a loop applying one kind of step all count as one job.',
    },
  },
  invariantInProse: {
    type: 'noul',
    instructions:
      'Does `function` keep an invariant through comments or through the caller remembering a rule, where a type, a guard value whose destructor runs the second step, a constructor that rejects bad input, or an enum could enforce it?',
    criteria: {
      true: 'A pairing such as charge then settle or acquire then release, a flag that must be set before or cleared after a step, an ordering of calls, or a value range that only a comment protects.',
      false: 'The types, ownership and control flow already enforce every rule the function relies on.',
    },
  },
  flagParameter: {
    type: 'noul',
    instructions:
      'Does `function` take a parameter whose value switches it between different behaviours, such as a boolean or mode flag, where two functions or an enum would make each call site say what it means?',
  },
  ambientInput: {
    type: 'noul',
    instructions:
      'Does `function` read or write the process environment or a mutable global inside its own logic, or read a clock whose value drives a decision, where a parameter, a value composed once in `main`, or a trait implemented by an adapter could carry it, so a test must set state outside the function to reach it?',
    criteria: {
      true: 'A call such as `env::var`, `std::env::set_var`, `std::env::remove_var` or a read of a mutable static in a function that also holds logic worth testing, a test helper that mutates the process environment, or a clock read that selects between branches.',
      false:
        'The function is `main`, a configuration parser that receives its source as a parameter, a thin adapter whose only job is the read, or a pure transform that uses a clock only for a fallback timestamp.',
    },
  },
  decisionTangledWithEffect: {
    type: 'noul',
    instructions:
      'Does `function` both decide what to do and perform it, so a test cannot check the decision without running the effect, where a pure function returning the decision as a value or an enum, called by a thin function that performs it, would let a test pass a value and read a value?',
    criteria: {
      true: 'Branching on parsed or measured input interleaved with network, disk or queue calls, or a retry, routing or batching rule that only runs against a live client.',
      false:
        'The function only performs one effect, already takes its decision as a parameter, or is a retry loop around calls to a trait, because a fake of that trait already lets a test drive the loop.',
    },
  },
  duplicate: {
    type: 'noul',
    instructions:
      'Does an entry in `other_functions` repeat the same sequence of steps as `function`, apart from names and the values it works on?',
  },
} as const;

type Answer =
  | { type: 'noul'; noul: number }
  | { type: 'choice'; choice: string; probabilities: Record<string, number>; confidence: number };

async function askJev(state: unknown, questions: Record<string, unknown>): Promise<Record<string, Answer>> {
  const key = process.env.TYPESAFE_API_KEY;
  if (!key) {
    throw new Error('TYPESAFE_API_KEY is not set');
  }
  for (let attempt = 1; ; attempt++) {
    const response = await fetch(JEV_URL, {
      method: 'POST',
      headers: { authorization: `Bearer ${key}`, 'content-type': 'application/json' },
      body: JSON.stringify({ model: 'jev-latest', state, questions }),
      signal: AbortSignal.timeout(60_000),
    });
    if (response.ok) {
      return ((await response.json()) as { answers: Record<string, Answer> }).answers;
    }
    const retryable = response.status === 429 || response.status === 529 || response.status >= 500;
    if (!retryable || attempt === MAX_ATTEMPTS) {
      throw new Error(`Jev answered ${response.status}: ${await response.text()}`);
    }
    await new Promise((resolve) => setTimeout(resolve, 500 * 2 ** attempt));
  }
}

const noulOf = (answers: Record<string, Answer>, name: string) =>
  (answers[name] as { noul: number } | undefined)?.noul ?? null;

type HunkAnswers = HunkSignals & { triggers: Record<EvidenceTrigger, number> };

async function askHunk(state: HunkState): Promise<HunkAnswers> {
  const criteria: Record<string, string> = { ...ACTION_CRITERIA };
  if (state.single_use_items?.length) {
    criteria.inline = INLINE_CRITERION;
  }
  if (state.existing_items?.length) {
    criteria.reuse = REUSE_CRITERION;
  }
  const answers = await askJev(state, {
    ...PART_QUESTIONS,
    ...TRIGGER_QUESTIONS,
    action: {
      type: 'choice',
      instructions:
        'What should become of the change to `file`, shown in `diff`, in a pull request whose only goal is the one `description` states? Judge the change against that goal alone. A change that is good on its own, and that the goal does not need, does not belong.',
      criteria,
    },
  });
  const action = answers.action as { choice: HunkAction; confidence: number };
  return {
    action: { choice: action.choice, confidence: action.confidence },
    parts: Object.fromEntries(MOVING_PARTS.map((part) => [part, noulOf(answers, part)!])) as Record<MovingPart, number>,
    triggers: Object.fromEntries(EVIDENCE_TRIGGERS.map((trigger) => [trigger, noulOf(answers, trigger)!])) as Record<
      EvidenceTrigger,
      number
    >,
  };
}

async function mapLimited<T, R>(items: T[], limit: number, run: (item: T) => Promise<R>): Promise<R[]> {
  const results: R[] = new Array(items.length);
  let next = 0;
  const workers = Array.from({ length: Math.min(limit, items.length) }, async () => {
    while (next < items.length) {
      const index = next++;
      results[index] = await run(items[index]);
    }
  });
  await Promise.all(workers);
  return results;
}

function readDiff(repo: string, base: string | undefined, diffFile: string | undefined): string {
  if (diffFile) {
    return readFileSync(diffFile, 'utf8');
  }
  const git = (...args: string[]) =>
    execFileSync('git', ['-C', repo, ...args], { encoding: 'utf8', maxBuffer: 1 << 28 });
  const mergeBase = git('merge-base', base ?? 'origin/HEAD', 'HEAD').trim();
  return git('diff', '--no-color', '--no-ext-diff', '-M', mergeBase);
}

function readSource(repo: string, path: string): string | undefined {
  try {
    return readFileSync(join(repo, path), 'utf8');
  } catch {
    return undefined;
  }
}

function fileDiffText(file: FileDiff): string {
  const text = file.hunks.map((hunk) => hunk.lines.map((line) => `${line.kind}${line.text}`).join('\n')).join('\n@@\n');
  return text.length > FILE_DIFF_CHARS_MAX ? `${text.slice(0, FILE_DIFF_CHARS_MAX)}\n[truncated]` : text;
}

type Concern = { id: string; statement: string };

type FileScope = {
  path: string;
  added: number;
  removed: number;
  generated: boolean;
  mechanicalLines: number;
  handLines: number;
};

/** The unit a concern is assigned to: a whole file, or one hunk of a large one. */
type Piece = {
  path: string;
  /** First new-side line of the hunk, or 1 for a whole file. */
  line: number;
  lines: number;
  diff: string;
  addedText: string;
  concern?: { choice: string; confidence: number };
};

const addedTextOf = (hunks: FileDiff['hunks']) =>
  hunks.flatMap((hunk) => hunk.lines.filter((line) => line.kind === '+').map((line) => line.text)).join('\n');

function hunkPiece(path: string, hunk: FileDiff['hunks'][number]): Piece {
  const text = hunk.lines.map((line) => `${line.kind}${line.text}`).join('\n');
  return {
    path,
    line: hunk.lines.find((line) => line.newLine !== undefined)?.newLine ?? 1,
    lines: hunk.lines.filter((line) => line.kind !== ' ').length,
    diff: text.length > FILE_DIFF_CHARS_MAX ? `${text.slice(0, FILE_DIFF_CHARS_MAX)}\n[truncated]` : text,
    addedText: addedTextOf([hunk]),
  };
}

function piecesOf(file: FileDiff, handLines: number): Piece[] {
  if (handLines < HUNK_PIECES_LINES_MIN || file.hunks.length < 2) {
    return [
      { path: file.path, line: 1, lines: handLines, diff: fileDiffText(file), addedText: addedTextOf(file.hunks) },
    ];
  }
  return file.hunks.map((hunk) => hunkPiece(file.path, hunk));
}

/** Every line of the repository that mentions one of `names` as a whole word. */
function grepOccurrences(repo: string, names: string[]): Occurrence[] {
  if (names.length === 0) {
    return [];
  }
  let output: string;
  try {
    output = execFileSync(
      'git',
      [
        '-C',
        repo,
        'grep',
        '-n',
        '-w',
        '-F',
        '-I',
        '-z',
        '--no-color',
        '--untracked',
        ...names.flatMap((name) => ['-e', name]),
      ],
      { encoding: 'utf8', maxBuffer: 1 << 28, stdio: ['ignore', 'pipe', 'ignore'] },
    );
  } catch {
    // No match, or no repository to search. Either way `inline` and `reuse` are not offered.
    return [];
  }
  return output.split('\n').flatMap((row) => {
    const [path, line, ...text] = row.split('\0');
    return text.length > 0 ? [{ path, line: Number(line), text: text.join('\0') }] : [];
  });
}

type ScoredHunk = {
  path: string;
  line: number;
  lines: number;
  signals: HunkSignals;
  finding: HunkFinding;
  singleUseItems: string[];
  existingItems: string[];
  triggers: Record<EvidenceTrigger, number>;
};

const isNoise = (hunk: ScoredHunk) => hunk.finding.action === 'split' || hunk.finding.action === 'revert';

async function scoreHunks(repo: string, files: FileDiff[], description: string, describesUserStory: number | null) {
  const hunks = files
    .flatMap((file) =>
      file.hunks.map((hunk) => ({
        piece: hunkPiece(file.path, hunk),
        addedLines: new Set(hunk.lines.filter((line) => line.kind === '+').map((line) => line.newLine!)),
      })),
    )
    .filter(({ piece }) => piece.lines > 0)
    .sort((a, b) => b.piece.lines - a.piece.lines);
  const judged = hunks
    .slice(0, HUNKS_MAX)
    .map((hunk) => ({ ...hunk, layers: layersDefined(hunk.piece.path, hunk.piece.addedText) }));
  const occurrences = grepOccurrences(
    repo,
    [...new Set(judged.flatMap((hunk) => hunk.layers))].slice(0, LAYER_NAMES_MAX),
  );
  const scored = await mapLimited(judged, CONCURRENCY, async ({ piece, addedLines, layers }): Promise<ScoredHunk> => {
    const evidence = layers.map((name) => itemEvidence(name, { path: piece.path, lines: addedLines }, occurrences));
    const singleUseItems = evidence.filter((item) => item.uses === 1).map((item) => item.name);
    const existingItems = evidence.flatMap((item) => item.definedElsewhere.map((site) => `${item.name} at ${site}`));
    const { triggers, ...signals } = await askHunk({
      description: description.slice(0, DESCRIPTION_CHARS_MAX),
      file: piece.path,
      diff: piece.diff,
      ...(singleUseItems.length ? { single_use_items: singleUseItems } : {}),
      ...(existingItems.length ? { existing_items: existingItems } : {}),
    });
    return {
      path: piece.path,
      line: piece.line,
      lines: piece.lines,
      signals,
      finding: hunkFinding(signals),
      singleUseItems,
      existingItems,
      triggers,
    };
  });
  const evidence = evidenceOwed(
    scored.flatMap((hunk, index) => (isNoise(hunk) ? [] : [{ ...hunk, addedText: judged[index].piece.addedText }])),
    describesUserStory,
  );
  return { ...snrOf(scored), hunks: scored, hunksNotJudged: hunks.length - judged.length, evidence };
}

async function scoreUnits(units: FunctionUnit[]) {
  const ranked = [...units].sort((a, b) => b.bodyLines - a.bodyLines).slice(0, UNITS_MAX);
  return mapLimited(ranked, CONCURRENCY, async (unit) => {
    const others = units.filter((other) => other !== unit);
    const neighbours = [
      ...others.filter((other) => other.path === unit.path),
      ...others.filter((other) => other.path !== unit.path),
    ]
      .slice(0, NEIGHBOURS_MAX)
      .map((other) => other.text.slice(0, 800));
    const { duplicate, ...always } = UNIT_QUESTIONS;
    const answers = await askJev(
      {
        function: unit.text.slice(0, FUNCTION_CHARS_MAX),
        path: unit.path,
        other_functions: neighbours,
      },
      neighbours.length > 0 ? { ...always, duplicate } : always,
    );
    const signals: UnitSignals = {
      severalJobs: noulOf(answers, 'severalJobs')!,
      invariantInProse: noulOf(answers, 'invariantInProse')!,
      flagParameter: noulOf(answers, 'flagParameter')!,
      duplicate: noulOf(answers, 'duplicate'),
      ambientInput: noulOf(answers, 'ambientInput')!,
      decisionTangledWithEffect: noulOf(answers, 'decisionTangledWithEffect')!,
    };
    const { text: _text, ...shape } = unit;
    return { ...shape, signals, ...unitVerdict(signals, unit) };
  });
}

async function audit(repo: string, diff: string, body: string | undefined, concerns: Concern[] | undefined) {
  const files = parseDiff(diff);
  const mechanical = mechanicalLines(files);
  const sources = new Map<string, string | undefined>(files.map((file) => [file.path, readSource(repo, file.path)]));

  const fileScopes: FileScope[] = files.map((file) => {
    const generated = isGenerated(file.path, sources.get(file.path));
    const mechanicalCount = generated ? 0 : (mechanical.get(file.path) ?? 0);
    const changed = file.added + file.removed;
    return {
      path: file.path,
      added: file.added,
      removed: file.removed,
      generated,
      mechanicalLines: mechanicalCount,
      handLines: generated ? 0 : Math.max(0, changed - mechanicalCount),
    };
  });
  const handLines = fileScopes.reduce((sum, file) => sum + file.handLines, 0);

  let multipleProblems: number | null = null;
  let describesUserStory: number | null = null;
  if (body) {
    const answers = await askJev({ description: body }, DESCRIPTION_QUESTIONS);
    multipleProblems = noulOf(answers, 'multipleProblems');
    describesUserStory = noulOf(answers, 'describesUserStory');
  }

  let linesByConcern: Map<string, number> | null = null;
  let pieces: Piece[] = [];
  let order: ConcernOrder = { before: [], entangled: [] };
  if (concerns && concerns.length > 0) {
    const criteria: Record<string, string> = Object.fromEntries(
      concerns.map((concern) => [concern.id, concern.statement]),
    );
    criteria.wiring =
      'Connects the other concerns without a decision of its own: a constructor argument, a re-export, a config field passed through, a call site updated for a new signature.';
    criteria.unrelated = 'Serves none of the listed concerns.';
    pieces = fileScopes
      .filter((scope) => scope.handLines > 0)
      .flatMap((scope) => piecesOf(files.find((candidate) => candidate.path === scope.path)!, scope.handLines));
    await mapLimited(pieces, CONCURRENCY, async (piece) => {
      const answers = await askJev(
        { file: piece.path, diff: piece.diff },
        {
          concern: {
            type: 'choice',
            instructions:
              'Which concern does the change to `file`, shown in `diff`, serve? A test, test helper or fixture serves the concern whose behaviour it checks.',
            criteria,
          },
        },
      );
      const answer = answers.concern as { choice: string; confidence: number };
      piece.concern = { choice: answer.choice, confidence: answer.confidence };
    });
    linesByConcern = new Map();
    const addedTextByConcern = new Map<string, string>();
    for (const piece of pieces) {
      const concern = piece.concern!.choice;
      linesByConcern.set(concern, (linesByConcern.get(concern) ?? 0) + piece.lines);
      addedTextByConcern.set(concern, `${addedTextByConcern.get(concern) ?? ''}\n${piece.addedText}`);
    }
    addedTextByConcern.delete('wiring');
    addedTextByConcern.delete('unrelated');
    order = concernOrder(addedTextByConcern);
  }

  const handWrittenPaths = new Set(fileScopes.filter((scope) => scope.handLines > 0).map((scope) => scope.path));
  const snr = body?.trim()
    ? await scoreHunks(
        repo,
        files.filter((file) => handWrittenPaths.has(file.path)),
        body,
        describesUserStory,
      )
    : null;

  const units: FunctionUnit[] = [];
  for (const file of files) {
    const source = sources.get(file.path);
    const scope = fileScopes.find((candidate) => candidate.path === file.path)!;
    if (!source || scope.generated || scope.handLines === 0) {
      continue;
    }
    const added = new Set(
      file.hunks.flatMap((hunk) => hunk.lines.filter((line) => line.kind === '+').map((line) => line.newLine!)),
    );
    units.push(...functionsTouched(file.path, source, added));
  }
  const scoredUnits = await scoreUnits(units);

  const verdict: ScopeVerdict = scopeVerdict({ handLines, multipleProblems, linesByConcern });
  return {
    summary: {
      files: files.length,
      changedLines: fileScopes.reduce((sum, file) => sum + file.added + file.removed, 0),
      generatedLines: fileScopes
        .filter((file) => file.generated)
        .reduce((sum, file) => sum + file.added + file.removed, 0),
      mechanicalLines: fileScopes.reduce((sum, file) => sum + file.mechanicalLines, 0),
      handLines,
      multipleProblems,
      ...verdict,
      thresholds: DEFAULT_THRESHOLDS,
    },
    concerns: linesByConcern ? Object.fromEntries(linesByConcern) : null,
    order: {
      before: order.before.map(([owner, user]) => `${owner} before ${user}`),
      entangled: order.entangled.map(([first, second]) => `${first} and ${second}`),
    },
    files: fileScopes,
    pieces: pieces.map(({ diff: _diff, addedText: _added, ...piece }) => piece),
    functions: scoredUnits,
    exemptions: addedExemptions(files),
    snr,
  };
}

const hunkNeedsDecision = (hunk: ScoredHunk) => hunk.finding.action !== 'keep' && hunk.finding.action !== 'look';

function renderSnr(snr: NonNullable<Awaited<ReturnType<typeof audit>>['snr']>): string[] {
  const out = [
    `Signal: ${snr.tier}. ${snr.lines - snr.noiseLines} of ${snr.lines} lines in ${snr.hunks.length} hunks serve the description (${snr.signalShare.toFixed(2)}). ${snr.partsFound} moving parts, ${snr.partsAvoidable} avoidable.`,
  ];
  if (snr.hunksNotJudged > 0) {
    out.push(`  ${snr.hunksNotJudged} smaller hunks were not judged.`);
  }
  const where = (hunk: ScoredHunk) => {
    const parts = hunk.finding.parts.map((part) => PART_LABELS[part]).join(', ');
    return `    ${hunk.path}:${hunk.line} ${hunk.lines} lines${parts ? `, ${parts}` : ''}`;
  };
  const confidence = (hunk: ScoredHunk) => `(conf ${hunk.signals.action.confidence.toFixed(2)})`;
  const group = (title: string, hunks: ScoredHunk[], line: (hunk: ScoredHunk) => string) => {
    if (hunks.length > 0) {
      out.push(`  ${title}:`, ...hunks.map(line));
    }
  };
  const withAction = (action: HunkFinding['action']) => snr.hunks.filter((hunk) => hunk.finding.action === action);
  group('Move to its own pull request', withAction('split'), (hunk) => `${where(hunk)} ${confidence(hunk)}`);
  group('Drop from this change', withAction('revert'), (hunk) => `${where(hunk)} ${confidence(hunk)}`);
  group('Simplify', [...withAction('inline'), ...withAction('hardcode'), ...withAction('reuse')], (hunk) => {
    const fix = {
      inline: `inline ${hunk.singleUseItems.join(', ')}, which has one use`,
      hardcode: 'use a constant in place of the option',
      reuse: `use the existing ${hunk.existingItems.join(', ')}`,
    }[hunk.finding.action as 'inline' | 'hardcode' | 'reuse'];
    return `${where(hunk)}: ${fix} ${confidence(hunk)}`;
  });
  group(
    'Moving parts the goal needs',
    withAction('keep').filter((hunk) => hunk.finding.parts.length > 0),
    where,
  );
  group(
    'Worth a look',
    withAction('look'),
    (hunk) => `${where(hunk)} (${hunk.signals.action.choice} ${hunk.signals.action.confidence.toFixed(2)})`,
  );
  if (snr.evidence.length > 0) {
    out.push('', 'Evidence the reviewer needs:');
    for (const { kind, sites, note } of snr.evidence) {
      out.push(`  ${kind}: ${EVIDENCE_LABELS[kind]}${note ? ` (${note})` : ''}`);
      if (sites.length > 0) {
        out.push(`    ${sites.join(', ')}`);
      }
    }
  }
  return out;
}

// Exit status of `--check` when the report holds a finding the agent must
// decide. Any other non-zero status means the scorer itself failed.
const EXIT_NEEDS_DECISION = 3;

function needsDecision(scored: { actions: readonly string[]; uncertain: readonly unknown[] }): boolean {
  return !scored.actions.includes('keep') || scored.uncertain.length > 0;
}

function renderText(report: Awaited<ReturnType<typeof audit>>): string {
  const summary = report.summary;
  const fmt = (value: number | null) => (value === null ? '-' : value.toFixed(2));
  const out: string[] = [
    `${summary.files} files, ${summary.changedLines} changed lines: ${summary.generatedLines} generated, ${summary.mechanicalLines} mechanical, ${summary.handLines} hand-written.`,
    `Description: multiple problems ${fmt(summary.multipleProblems)}.`,
    `Verdict: ${summary.verdict}${summary.reasons.length ? ` (${summary.reasons.join('; ')})` : ''}`,
    ...(report.snr ? renderSnr(report.snr) : ['Signal: not scored, because no description states the goal.']),
  ];
  if (report.concerns) {
    out.push('', 'Hand-written lines per concern:');
    for (const [concern, lines] of Object.entries(report.concerns)) {
      out.push(`  ${concern}: ${lines}`);
      for (const piece of report.pieces.filter((candidate) => candidate.concern?.choice === concern)) {
        out.push(`    ${piece.path}:${piece.line} ${piece.lines} (conf ${piece.concern!.confidence.toFixed(2)})`);
      }
    }
    if (report.order.before.length || report.order.entangled.length) {
      out.push(
        '',
        'Order:',
        ...report.order.before.map((edge) => `  ${edge}`),
        ...report.order.entangled.map((pair) => `  ${pair} use each other's items`),
      );
    }
  }
  if (report.exemptions.length > 0) {
    out.push('', 'Added exemptions (each needs a lift, or a reason a reader can check):');
    for (const exemption of report.exemptions) {
      out.push(`  ${exemption.path}:${exemption.line} ${exemption.text}`);
    }
  }
  out.push('', 'Functions:');
  for (const unit of report.functions) {
    if (!needsDecision(unit)) {
      continue;
    }
    const { severalJobs, invariantInProse, flagParameter, duplicate, ambientInput, decisionTangledWithEffect } =
      unit.signals;
    out.push(
      `  ${unit.path}:${unit.startLine}-${unit.endLine} ${unit.name} [${unit.actions.join(', ')}]${unit.uncertain.length ? ` uncertain: ${unit.uncertain.join(', ')}` : ''}`,
      `    several-jobs ${severalJobs.toFixed(2)} invariant-in-prose ${invariantInProse.toFixed(2)} flag ${flagParameter.toFixed(2)} duplicate ${fmt(duplicate)} ambient-input ${ambientInput.toFixed(2)} decision-with-effect ${decisionTangledWithEffect.toFixed(2)} | ${unit.bodyLines} lines, ${unit.params} params, nesting ${unit.maxNesting}, ${unit.commentLines} comment lines`,
    );
  }
  return out.join('\n');
}

type LabelledCase =
  | { kind: 'description'; name: string; description: string; expect: 'one-problem' | 'split' }
  | {
      kind: 'hunk';
      name: string;
      description: string;
      path: string;
      diff: string;
      singleUseItems?: string[];
      existingItems?: string[];
      expect: HunkAction;
    }
  | { kind: 'function'; name: string; path: string; code: string; others?: string[]; expect: UnitAction[] };

async function calibrate(file: string): Promise<string> {
  const cases = JSON.parse(readFileSync(file, 'utf8')) as LabelledCase[];
  const lines = await mapLimited(cases, CONCURRENCY, async (labelled) => {
    if (labelled.kind === 'description') {
      const { multipleProblems } = DESCRIPTION_QUESTIONS;
      const answers = await askJev({ description: labelled.description }, { multipleProblems });
      const multiple = noulOf(answers, 'multipleProblems')!;
      const got = multiple >= DEFAULT_THRESHOLDS.flag ? 'split' : 'one-problem';
      return {
        agrees: got === labelled.expect,
        line: `${labelled.name}: expect ${labelled.expect} got ${got}\n     multiple ${multiple.toFixed(2)}`,
      };
    }
    if (labelled.kind === 'hunk') {
      const signals = await askHunk({
        description: labelled.description,
        file: labelled.path,
        diff: labelled.diff,
        ...(labelled.singleUseItems ? { single_use_items: labelled.singleUseItems } : {}),
        ...(labelled.existingItems ? { existing_items: labelled.existingItems } : {}),
      });
      const { action, parts } = hunkFinding(signals);
      return {
        agrees: action === labelled.expect,
        line: `${labelled.name}: expect ${labelled.expect} got ${action}\n     ${signals.action.choice} ${signals.action.confidence.toFixed(2)} | parts [${parts}]`,
      };
    }
    const [unit] = functionsTouched(
      labelled.path,
      labelled.code,
      new Set(labelled.code.split('\n').map((_, index) => index + 1)),
    );
    if (!unit) {
      return { agrees: false, line: `${labelled.name}: no function found` };
    }
    const others = labelled.others ?? [];
    const { duplicate, ...always } = UNIT_QUESTIONS;
    const answers = await askJev(
      { function: unit.text, path: labelled.path, other_functions: others },
      others.length > 0 ? { ...always, duplicate } : always,
    );
    const signals: UnitSignals = {
      severalJobs: noulOf(answers, 'severalJobs')!,
      invariantInProse: noulOf(answers, 'invariantInProse')!,
      flagParameter: noulOf(answers, 'flagParameter')!,
      duplicate: noulOf(answers, 'duplicate'),
      ambientInput: noulOf(answers, 'ambientInput')!,
      decisionTangledWithEffect: noulOf(answers, 'decisionTangledWithEffect')!,
    };
    const { actions, uncertain } = unitVerdict(signals, unit);
    const expectKeep = labelled.expect.includes('keep');
    const agrees = expectKeep ? actions.includes('keep') : !actions.includes('keep');
    return {
      agrees,
      line: `${labelled.name}: expect [${labelled.expect}] got [${actions}]${uncertain.length ? ` ?${uncertain}` : ''}\n     several-jobs ${signals.severalJobs.toFixed(2)} invariant-in-prose ${signals.invariantInProse.toFixed(2)} flag ${signals.flagParameter.toFixed(2)} duplicate ${signals.duplicate?.toFixed(2) ?? '-'} ambient-input ${signals.ambientInput.toFixed(2)} decision-with-effect ${signals.decisionTangledWithEffect.toFixed(2)} | ${unit.bodyLines} lines`,
    };
  });
  const agreed = lines.filter((result) => result.agrees).length;
  return [
    ...lines.map((result) => `${result.agrees ? 'ok  ' : 'MISS'} ${result.line}`),
    '',
    `${agreed}/${lines.length} agree.`,
  ].join('\n');
}

const { values } = parseArgs({
  options: {
    base: { type: 'string' },
    diff: { type: 'string' },
    repo: { type: 'string', default: '.' },
    body: { type: 'string' },
    concerns: { type: 'string' },
    text: { type: 'boolean', default: false },
    check: { type: 'boolean', default: false },
    calibrate: { type: 'string' },
  },
});

if (values.calibrate) {
  process.stdout.write(`${await calibrate(values.calibrate)}\n`);
} else {
  const report = await audit(
    values.repo!,
    readDiff(values.repo!, values.base, values.diff),
    values.body ? readFileSync(values.body, 'utf8') : undefined,
    values.concerns ? (JSON.parse(readFileSync(values.concerns, 'utf8')) as Concern[]) : undefined,
  );
  process.stdout.write(`${values.text ? renderText(report) : JSON.stringify(report, null, 2)}\n`);
  if (
    values.check &&
    (report.summary.verdict !== 'one-problem' ||
      report.functions.some(needsDecision) ||
      report.exemptions.length > 0 ||
      (report.snr?.hunks.some(hunkNeedsDecision) ?? false))
  ) {
    process.exitCode = EXIT_NEEDS_DECISION;
  }
}
