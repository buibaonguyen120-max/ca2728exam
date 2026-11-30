# CA 2027–2028 Teaching LMS — project handoff

Read this first. It summarises everything built so far so you can continue without the old chat.

## What this is
A single-file web app (`index.html`, ~1,370 lines, vanilla JS, no build step) for running English exams:
teachers import tests, create *challenges* (runs) students join by code/link, students take timed exams,
teachers see results, reports and exports. Backend is **Supabase** (Postgres + Auth + Storage), almost all logic in
`SECURITY DEFINER` RPC functions. Hosted on **Netlify** (deploys from GitHub `main`; publish dir `/`, no build command).
Teacher/user speaks **Vietnamese**; UI is English with some bilingual text (parent report). Users are on iPad/iPhone Safari a lot.

## Hard rules
- Keep it ONE file (`index.html`), no framework, no build. Supabase client is loaded from jsDelivr.
- The Supabase anon key in `CFG` is public by design; never put a service-role key anywhere.
- Never trust the client: grading/keys/time limits are enforced in SQL functions.
- After every edit run the syntax check:
  `node -e "const s=require('fs').readFileSync('index.html','utf8');[...s.matchAll(/<script(?![^>]*src)[^>]*>([\s\S]*?)<\/script>/g)].forEach(x=>new Function(x[1]));console.log('ok')"`
- No browser was available in the previous environment, so **UI was never visually verified**. If you can, open it and check mobile (≤860px) layouts.
- Edit style that worked well: small Python/`sed` replacements with an assertion that the target string occurs exactly once.

## Files
- `index.html` — the whole app. CSS is in several `<style>` blocks; later blocks override earlier ones
  (ids: `login-css`, `mobile-fix-css`, `rpt-css`, `live-css`, `fix-gaps-css`, `fix-features-css`).
- `sql/11…22` — migrations, run in Supabase SQL Editor **in numeric order** (01–10 are the user's original schema; not included).
  - 18 flashcards: tables `decks, deck_cards, deck_members, card_progress` (RLS on, no policies → RPC only);
    RPCs `save_deck, delete_deck, join_deck, leave_deck, my_decks, get_deck, due_cards, review_card, star_card, deck_progress`.
    Leitner boxes 0–5 (waits 0/1/3/7/16/35 days); a right answer only promotes a card when it is due; wrong → box 1, due in 10 min.
    UI lives in `<style id="flash-css">` + `<script id="flash-js">` at the end of index.html (nav id `flash`, routes `decks/deckv`,
    modes Flashcards / Learn / Match / Review, import by Tab/dash/colon/comma, share link `?deck=CODE`).
  - 19 classes: `classes` (belongs to a teacher `groups` row; groups/group_members/import_exam unchanged), `class_students`
    (students are NOT in group_members), `class_invites` (emails → membership via `claim_class_invites()` inside `my_assignments()`),
    `assignments(class_id, run_id, note)`. Due date = `runs.due_at`. RPCs `create_class, update_class, my_classes, class_roster,
    invite_students, remove_student, join_class, assign_run, unassign_run, run_classes, class_assignments, assignment_status,
    class_gradebook, my_assignments`; `class_status` is internal (revoked). Re-creates `join_run`/`start_attempt` (from 14/16):
    class members of an assigned class pass the invited-email check.
    Teacher UI in `classes-css` / `classes-js` (nav id `classes`, replaced the old "Import" nav item; Import is the
    "+ Import exam" button in Library and `RT_.imp` = "library"). Wraps `newch`/`mk` (class picker on Create challenge) and
    `ctlHtml`/`ctlm` (Classes row in challenge controls). Student side: `home` is wrapped → `asgFill()` replaces the
    "Assigned to you" placeholder (Start/Continue/Join/Result, due dates, teacher note, "Done and closed"), "+ Join a class"
    modal, and `?class=CODE` links (joined after sign-in).
  - 20 deck_classes: `deck_assignments(class_id, deck_id, note, due_at)`; replaces `fc_can_see` (class students of an
    assigned, non-archived class can see/study the deck) and `my_decks` (adds `classes`). RPCs `assign_deck, unassign_deck,
    deck_classes, class_decks, class_deck_progress, my_deck_tasks`; `class_deck_status` is internal (revoked).
    UI in `picker-css` / `picker-js` (last block): searchable picker `pkHtml/pkF/pkVals` (accent-insensitive via `vn()`,
    tag chips) used by Create challenge (replaces the `#nt` dropdown, which stays hidden and holds the value),
    class "Assign a test", "Assign a deck" and deck "Assign to class"; class tab `decks` (per-student deck progress);
    student home lists assigned decks (`dkRow`). Class tabs are now Students · Tests · Flashcards · Grades.
  - 21 time_up_state: re-creates `class_status`, `class_assignments`, `assignment_status`, `my_assignments` with state
    `timed_out` (attempt still in_progress after its deadline or after the run ended). Reporting only, no data change.
  - 22 study_history: `study_events` (every answer with mode flip/mcq/typing/review + session id; Match games via
    `log_match`). `review_card(p_card,p_correct,p_mode?,p_session?)` replaces the 2-arg version (dropped; 2-arg calls still work).
    Teacher reads `student_deck_history(deck, student, class?)`. Client: `FS.sid` per session (set in `fcShell`), `fcRev` sends
    the mode and falls back to the 2-arg call if sql/22 is missing (`FCOLD`). Teacher clicks a student row (`dpRow`) → `dpHist`.
- Speed: Supabase (Mumbai) answers in 0.7–2 s per call from Vietnam (measured 30/11, other sites 0.2–0.6 s). Read calls of
  classes/flashcards go through `rpcSW(name,args,onFresh)` (classes-js): cached result shown at once, refreshed in the background
  (>3 s old), `onFresh` re-renders if the route is still current (`RTK` token). Any RPC whose name is not in `RC_READ` clears the
  cache. Add new read RPCs to `RC_READ`. `classv` prefetches the tab data in parallel with the roster; deck page loads
  `deck_classes` once and passes it to `deckClassProg(L)`. Writes through `SB.from(...)` do NOT clear the cache.
- Page transitions (`go()` in ui-v2 block): no sliding ghost / staggered rise any more; one 150 ms fade when the section
  changes, nothing within the same section (tabs, refresh). The tab highlight pill still slides.
- Flashcards teacher view (`VIEW=="t"`): deck page shows "Class progress" (`deckClassProg`, per assigned class) and hides the
  study modes in a "Try the study modes yourself" `<details>`; deck list shows assigned classes instead of own progress.
- Exam saving: a non-network rejection from `save_answer` calls `badAns(id,msg)` (red toast, `R.bad`), not a silent drop.
- Import from Word (.docx): `<script id="docx-js">` + `docx-css` at the end of index.html. `DX.read(bytes, inflate)` unzips with
  `DecompressionStream` (no library), reads paragraphs/tables/**bold**/[[underline]], writes out Word auto-numbering (lists that share
  an abstractNum continue counting; `lvlOverride` may redefine the level) and soft line breaks. `DX.parse(lines)` → `{exam, warnings,
  report}` in the same JSON as a .json import (types mcq, gap_fill, word_formation, error_id, paragraph_gap, sentence_transformation),
  answer key from "N. X" lines, "Câu/Chọn" grids, or unnumbered lists matched to "Part N". `impRead` sends .docx to `impDocx`, then the
  usual review + `import_exam`. Check changes with `node tools/docx-check.js [file.docx] [--json out.json]` (runs the code inside
  index.html). Samples: the 3 teacher exams (Dec/Oct 2026, B2+) — Dec matches the hand-made JSON on 59/70 items; the rest differ
  because of the Word file itself (stray quote in 59, the word-form key 91–100 belongs to another text).
- Inline handlers: never write `onclick="open(...)"` — inside an HTML attribute `open` resolves to `document.open` and
  wipes the page. Use `window.open(...)` (the app's `open` replaces window.open).
  - 11 import_exam keeps passages/word bank; audio bucket + policies.
  - 12 audio bucket hardening; imported tests default `reveal_policy='after_submit'`.
  - 13 recording replays: `recordings.max_plays`, `attempt_recording_plays.plays`, RPCs `set_recording_max_plays`, `list_recording_limits`, `my_recording_plays`, `replay_recording`, safer `finish_play`.
  - 14 invited emails: `runs.allowed_emails text[]`, `set_run_emails`, `join_run` checks the list.
  - 15 OPTIONAL: `create_run` copies `tests.reveal_policy`. Only needed if `runs.reveal_policy` has a non-null column default (get_result already does `coalesce(run, test)`).
  - 16 timer starts at "Start": `start_attempt` no longer sets deadline when a time limit exists; new `begin_attempt`; `get_paper` returns `time_limit_min`; start_attempt also enforces invited emails.
  - 17 live room: `runs.allow_guests`, `runs.show_leaderboard`; `live_start` (5 s countdown via future `started_at`), `get_paper` hides paper until `started_at<=now()`, `live_lobby`, `join_live_guest`, `set_live_options`, `live_leaderboard`.
- `exams/` — import JSON examples (format below) and the source docx of the 40-question test.

## Data model (as known)
`profiles(role: student|mentor|admin)`, `groups/group_members`, `tests → parts → sections → questions` (+`question_keys` hidden),
`runs(test_id, mode: live|public|homework?, status: lobby|live|open|ended, join_code, snapshot jsonb incl. keys, time_limit_min, due_at, extra_attempts, counted_policy, reveal_policy, show_correct_answers, allow_guests, show_leaderboard, allowed_emails, started_at)`,
`attempts(run_id, student_id, attempt_no, status in_progress|…, deadline_at, started_at, submitted_at, points_earned, points_possible, guest_name, guest_email, question_order, highlights, current_position, last_seen_at)`,
`answers(attempt_id, question_id, response, points, is_correct, version, comment)`, `risk_events(attempt_id, kind, detail jsonb, occurred_at)`,
`recordings`, `run_recording_state`, `attempt_recording_plays`. Guests use Supabase anonymous auth (`is_guest()`).
Key RPCs: `create_run, join_run, join_public, join_live_guest, start_attempt, begin_attempt, get_paper, save_answer, submit_attempt, finalize_attempt, get_result, live_*`, `log_risk, set_device, get_audio, start_play, finish_play`, `import_exam`.
Result visibility = `coalesce(runs.reveal_policy, tests.reveal_policy)` (`after_submit | after_end | never`); keys only returned if `runs.show_correct_answers`.

## Import JSON format (see `exams/`)
`{title, parts:[{title, sections:[{title, instruction, passage_md?, word_bank?, questions:[{title, type, skill, points, content, key}]}]}]}`
Types: `mcq` (content.prompt/options[{key,text}], key.correct[]), `gap_fill` (text with `___1___`, key.blanks{n:{accept[]}}),
`paragraph_gap` (text with `[61]`, paragraphs[{key,text}], key.slots), `error_id`, `word_formation` (content.text + base_word, key{base,accept[]}),
`matching`, `tfng`. Skills used: `vocab_grammar`, `listening`, `reading`. `**bold**` and `[[underline]]` are rendered by `fm()`.

## Code map (`index.html`, approx. line numbers)
Boot/auth: `boot` 331, `resumeT/resumeS` 336 (restore last teacher route / in-progress attempt), `login` 346, `terms` 357, `lgAside` (shared brand panel).
Student: `home` 566, `join` 366, `open` 369, `lobby` 381 (waiting room + countdown), `begin/begin2` 394, `put/flush` 481-492 (autosave, offline queue), `finish` 508, `result` 512, `liveBoard` 516, `rvStudent` 518 (answer review), flags `fgs/flag/nextFlag`, `qcells/CT` (per-blank progress grid).
Teacher: `page` 552, `swr` 864 (stale-while-revalidate wrapper + route recording `TRN`), `chl` 728, `runv` 732, `rload/rdraw` 735-738 (polls every 2 s live / 4 s otherwise), `ctlm/ctlHtml` 750-752, `liveRoom/liveOpt/liveGo` 756-763, `who` 755 (invite emails), `attv` 830, `csv`/`stCsv`, audio `aud/addRec/upl` 836-847, reports `rptOne/rptShow/rptRun/rptGo` 790-819 (print-to-PDF overlay, bilingual parent text, risk episodes via `repi/rdesc`).
Guests: `pubForm/pubStart` 883.

## Decisions & behaviours worth knowing
- Live flow: teacher `live_start` → status live with `started_at = now()+5s`; students poll `live_lobby` and auto-open the exam when the countdown ends.
- Public link and live-with-guests share `?public=CODE`; signed-in-only live uses `?join=CODE`.
- Risk events come with detail `{phase: leave|return, away_s, hidden_s, triggers, mouse, page, done, total, left_s…}`; report pairs leave/return into "episodes" and scores them.
- Mobile: DO NOT use `overflow-wrap:anywhere` on layout containers (it collapsed flex items to 1 char wide). Use `break-word`.
- Netlify free plan injects a "Powered by Netlify" badge bottom-right that overlaps the mobile bottom nav (turn off in Project configuration → General).

## Known gaps / ideas (not done)
1. Visual QA of every screen on a phone (user reported overlapping text; one round fixed Challenges list).
2. Confirm `end_run` finalizes in-progress attempts (leaderboard/results depend on it); `live_start` replaced `start_run` and may skip extra side effects (e.g. audio state).
3. Nickname field for live (names currently come from Google profile / guest name).
4. Role management UI (teachers are promoted by SQL: `update profiles set role='mentor'` + `group_members`).
5. Assignments/rosters: challenges are code-based only; no "assigned to me" list or "who hasn't joined".
6. `show_correct_answers` toggle exists only for live runs (`liveOpt`); add to homework/public settings.
7. Public-link identity is unverified (typed name/email; new browser = new person).
8. Region: Supabase is in Mumbai; user considered moving to Singapore (needs a new project + migration + new `CFG.url/key`).
9. Away-time per tab leave is recorded (`away_s`), but no per-question timing.
