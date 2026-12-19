# Context squashing for a slow local System 2 [P]

Status: **proposal** (plan.md, "Proposals 2026-12-17" (e)), from the user on a voice call, 2026-12-17: "it's one of
those things that works on System 2 and can be a learned automation that optimizes." Nothing here is built or decided.
The research behind it, with the full comparison of prior work, is the Claude Doc "Context management for slow local
models: an exploration" (2026-12-17, <https://claude.ai/artifact/RdQyvEXavoQbA7iYbMprND>; private to the user).

It fits the current direction (2026-12-17, Substrate S-308; Cascode PR #20): System 2 follows along between cycles,
a worker's change is provisional until the judge rules, and voice templates are a System 1 tier.

## 1. The problem

On a local model (usually llama.cpp), the cached prompt is reused only up to the first token that changed. An edit
near the top re-reads everything after it, at hundreds to a few thousand tokens a second on consumer hardware, so a
16k context can cost seconds to a minute. An agent that talks and works must keep its context tidy (tool output,
scratch work, stale detail) without ever making the user wait for that re-read. The opening is idle time: while a
reply is spoken, while the user thinks, and in Cascode while System 1 handles the routine steps, System 2's GPU is
often free.

The user, 2026-12-17: a Qwen model under Substrate "runs fast enough to do this kind of talking as long as it's not
thinking"; "if things need to be interrupted mid-turn, then there can be a note that there was an interruption and
can intelligently return afterwards."

## 2. Layout and cost

System 2's context, top to bottom:

1. **Frozen header:** system prompt, identity, tools, the skill. Never edited in a session (tools are masked, not
   removed, as Manus does).
2. **Summary:** the squashed past, rewritten only in batches.
3. **Notes:** one line per finished step or turn, appended.
4. **Raw tail:** the current turn with its tool output.

Cost of an edit ≈ tokens after the edit point ÷ prefill rate. Editing the tail is cheap, the summary costs the
summary and all after it, the header costs everything. Serialisation must be deterministic (key order, whitespace),
or the cache breaks silently.

## 3. Options

| Option | When | Latency the user sees | Cache invalidated | Quality risk | llama.cpp today |
|---|---|---|---|---|---|
| A. Squash at the tail | after each turn, while it is spoken | about none: only the note is prefilled | the last turn, which is at the end anyway | a note written with no hindsight | yes: resend with the turn replaced by its note; the shared prefix is reused |
| B. Batched squash in idle time | when notes pass a budget | none if done in the gap; a cold re-read of summary + notes if not | summary onward, once per batch | recursive summaries drift | yes, if the squash request is the normal prompt plus an instruction at the end |
| C. Shadow slot | any time: prefill the squashed context in a second slot, swap when warm | none | none on the live slot | as B | mostly: two slots and `id_slot`, twice the KV memory; slot save and restore |
| D. Compact the KV itself | any time | seconds | none in text | untested on agents; nothing readable | no: research code |

A first build: A every turn, B past a budget, C only if measurement shows B's cold re-reads reach the user. Raw
output that may be needed again goes to a file (recall storage), never back into the middle of the context.

The squash request must share the live prompt's prefix: one open repository measured cache hits on compaction rising
from 10.1% to 99.6%, and time to first token falling from 207 s to 3.1 s, when the compaction request kept the normal
prefix and appended its instruction.

## 4. The two-cycle voice turn

The user's design (2026-12-17): "we could get the first sentence processed through Kokoro, so there's a response within
1 second... if it's responding to user input, then thinking mode is off... And then as soon as it's done speaking, it
can run a second cycle, and thinking can be on."

1. **Reply cycle, thinking off.** Qwen's chat template already supports this: with thinking disabled it prefills an
   empty think block, so the model starts its answer at once. The first sentence goes to Kokoro as soon as it ends.
2. **Idle cycle, thinking on**, started when playback ends (or when the reply is fully generated, if the GPU is free
   while audio plays). One pass does three things: squash the turn (option A, or B past the budget), think about what
   the user may ask next (sleep-time compute), and leave its conclusions as a note.
3. **Keep thoughts as notes, not think blocks.** Qwen's template strips reasoning from assistant turns before the latest
   user message, so anything the idle cycle wants to keep must be written as an ordinary note at the tail. That strip
   also edits the tail only, so it costs little.
4. If the user speaks before the idle cycle finishes, it is cancelled or parked (section 5) and the reply cycle runs
   on the context as it stands.

## 5. Interruption flow

The aim: an interruption costs an append, never a rewrite, and the agent knows exactly what the user heard.

1. **Track word-level playback.** The TTS reports per-word timings (Kokoro-FastAPI's captioned-speech endpoint returns
   word timestamps with each audio chunk); the player reports the position actually played, not the position sent.
   Truncation follows playback, since audio buffered but unplayed was never heard.
2. **Tell real barge-in from backchannel.** "Mm-hmm", "right", a laugh or thinking aloud must not stop the reply.
   LiveKit's adaptive interruption classifies the incoming audio before stopping, without waiting for a transcript,
   suppresses it for the first second of agent speech, and drops only the backchannel from the transcript. Locally:
   a small System 1 classifier on audio or the first words (yield, keep talking, pause briefly), with VAD as the
   fallback. A short pause that turns out to be a backchannel resumes where it stopped.
3. **Stop and cancel.** On a real barge-in: stop playback, flush the TTS buffer, cancel the in-flight generation
   (OpenAI's Realtime API pairs `response.cancel` with this), and cancel or park any idle-cycle work. A squash or shadow
   prefill that had not finished is discarded; one that had finished may be kept, since the new user message is
   appended after it.
4. **Truncate at the last word played.** The assistant turn in context is cut to the words heard. Pipecat commits
   only the words actually played; OpenAI's `conversation.item.truncate` takes the played duration in milliseconds and
   deletes the unheard text; LiveKit marks the message as interrupted and can be off by a word or two. The turn is at
   the tail, so this is cheap.
5. **Append an interruption marker.** One line after the truncated turn: where speech stopped, what was not said
   (in a phrase, not the full text), and any tool call that was running. Example:
   `[interrupted after "the second option costs"; not said: the third option's cost; search for flights still running]`.
6. **Resume intelligently.** The next reply cycle sees the marker and the user's words, and decides: answer the
   interruption and drop the rest, answer and offer to finish ("want the third one too?"), or finish the point if the
   user asked to. A running job reports by appending a note when it lands.

What is new here compared with the voice frameworks: they truncate to what was heard; none records what was left
undone as state the model can resume from.

## 5a. Voice measures (the user, 2026-12-17) [P]

The local voice system is measured, and each measure is also something System 1 can learn. Tools named here are
candidates, marked [U] until read and tried.

| Measure | What it is for | How it is measured | What is learned |
|---|---|---|---|
| Speaker recognition | answer the user, not the television or someone else in the room; speech from another voice is not a barge-in | an embedding of the speaker checked against the user's enrolled voice (pyannote or SpeechBrain speaker embeddings [U]); false accept and false reject rates | the user's voice profile, updated from confirmed sessions |
| Word error rate | how well speech-to-text hears this user | word error rate on the user's own corrected transcripts, per session and per word class (names, project terms) | which words are misheard most often |
| Personal vocabulary | stop mishearing the user's names and terms ("Cascode" heard as "CAS code") | error rate on those words before and after | a word list built from the user's own corrections, given to speech-to-text as a prompt or hotword list (whisper.cpp's initial prompt [U]) and as a correction table after it |
| Barge-in versus thinking aloud | stop only for a real interruption; keep talking through "mm-hmm", a laugh, or the user musing | precision and recall of stops against the user's labels; false stops per session | the yield, continue or pause classifier of section 5, step 2 |

Corrections are feedback, not decisions: the user's correction of a transcript is an outcome (section 6), and no
measure's answer reaches the decision it scores.

## 5b. End of turn: when to answer (the user, 2026-12-17) [P]

The user: "there's probably like a decider model question that could be passed. To say, does this look like a complete
sentence? Should we trigger a response? Or should we wait for them to finish speaking? And maybe if they don't say
anything more after a certain amount of time, it falls back on responding."

A pause is not always a turn: in dictation or while thinking, the user pauses mid-thought, and a fixed silence timer
reads that as "your turn" and cuts in. End of turn is a decision, made on each pause:

1. **Signals.** Pause length so far (from VAD), the transcript of the turn so far, its audio, and the speaker's own
   history (how long they pause mid-thought).
2. **The question to the decider.** "Is this turn complete: answer now, or wait?", with its confidence. A small text
   model on the transcript answers whether the words read as finished (LiveKit's turn detector: a 135M model on the
   last four turns, about 50 ms on a CPU, which lengthens or shortens the silence timeout; reported 85% fewer
   unintended interruptions than VAD alone). An audio model hears intonation the words lack (Pipecat's Smart Turn:
   about 8M parameters on a Whisper Tiny base, 23 languages, BSD-2, run on the whole turn once VAD hears silence).
   TurnGPT (Ekstedt and Skantze, Findings of EMNLP 2020) showed that a language model's sense of syntactic and
   pragmatic completeness predicts turn shifts.
3. **Wait, then fall back.** On "wait", the timeout stretches; if the user stays silent past it, the agent answers
   anyway (the fallback the user named). The timeout is the decision's abstain branch, not a fixed constant.
4. **Speculate while waiting.** The reply cycle (section 4) may start on a likely-complete turn and be thrown away if
   the user goes on, the same rule as the shadow slot: use it only if nothing new arrived.

**What System 1 learns, per speaker.** Each cut-off is a labelled case: the agent answered, and the user kept talking
(or said "I wasn't done") within a second or two. Each over-long wait is the opposite case: the user stayed silent
until the fallback, or asked "are you there?". System 2 or the rule above decides at first; the ledger keeps every
pause with its outcome; System 1 is fitted per speaker (with speaker recognition, section 5a, saying who is speaking),
so this user's pauses get more patience and a quicker speaker gets less. A learned policy is provisional until the
judge passes it on held sessions, scored on cut-offs per hour and mean response delay together, so it cannot win by
always waiting or always answering. The outcome labels never reach the decision.

## 5c. The context layout as a search space, tested on Qwen (the user, 2026-12-17) [P]

The user: "I think we also need to be using streaming LLM for local models. With a rather large head block that has
the persistent components of the prompt. And we'll squash the tip." And: "this is kind of another configuration that
I'm just dreaming up, and I assume it will help, but we really need to test, right?" He said yes to adding it as
toggles, tested against held-out cases on the Qwen model, with the judge deciding.

The idea: the frozen header of section 2 is made large on purpose and doubles as StreamingLLM's attention sink; the
middle is a rolling window that may drop the oldest turns; the tip is squashed in chunks rather than every turn, so the
cache is rebuilt less often. What drops out of the window is gone from context, so anything worth keeping must
already be in a note, the summary or memory. (The user's related idea, recall and learning hooks before and after each
System 2 turn with recalled memories appended at the tail so the cache holds, is not yet written up.)

Every default here is a point in a search space (Substrate S-102), so the layout is a set of knobs, each declared with
its range the way a Morphogen cell declares its parameters:

| Knob | Range to try | Notes |
|---|---|---|
| streaming window | off, on | on: keep the head, drop the oldest middle turns when full. The closest built-in is llama.cpp's context shift (`--context-shift`, `n_keep` = head size), which re-positions the kept cache rather than keeping StreamingLLM's original positions [U: whether that matters for Qwen] |
| head block size | 1k, 2k, 4k, 8k tokens | system prompt, identity, tools, the skill, standing facts; never edited in a session |
| window size | the context size minus the head, e.g. 8k, 16k, 32k | bounded by KV memory on the user's GPU |
| squash cadence | every turn (option A), every 2, 4 or 8 turns, or when notes pass 10%, 25% or 50% of the window | chunks trade fewer cache rebuilds for a longer raw tail |
| squash timing | inline, while speaking (option B), shadow slot (option C) | |
| reply thinking | off, on | section 4 |

**Metrics, per configuration, on held-out sessions:**
- **Speed:** time to first audio, prefill seconds per turn, prompt tokens processed versus reused (llama.cpp's
  timings), cold re-reads per session.
- **Forgetting:** recall on probe questions about facts from early turns, from squashed turns and from turns that fell
  out of the window, scored against answers the agent never sees.

**Gate.** A configuration replaces the default only if Morphogen's judge passes it on held-out sessions: faster on
the speed measures with recall no worse than the baseline by more than a margin the user sets (open). The baseline is
today's layout (no window, squash every turn). Each run is a fixed scripted session on the user's Qwen model on
llama.cpp, with seeds, so the judge's A/A check applies: the same configuration twice must not pass. A search over
these knobs is itself a held-out-set spend, so the judge's verdict budget limits how many configurations are tried.

## 6. As a Cascode skill

Context management is a set of decisions System 2 makes now and System 1 can learn:

| Decision | Choices | Observed by |
|---|---|---|
| squash this turn | keep raw, note, note + file | turn size, tool output size, references in later turns |
| when to batch | now, wait, during next playback | notes size, idle-gap forecast, prefill rate |
| inline or delegate | inline, a separate context | expected tokens added vs tokens kept |
| after barge-in | answer and drop, answer and offer, finish | marker, user words |
| a pause | answer now, wait, wait then answer | pause length, transcript completeness, audio, the speaker's history |
| incoming audio | yield, continue, pause | acoustic features, first words, speaker match |
| a heard word | keep, correct from the personal vocabulary | the word, its confidence, the user's past corrections |

System 2 decides first and leaves its choices in the ledger; System 1 is trained on them as cases, the call rate falls
as the skill compiles. A learned policy is a provisional change, kept only if the judge (Morphogen) passes it on held
cases: time to first audio, cold re-reads per session, and answer quality on probes that need facts from squashed
turns. Reward and probe answers never reach the decision (this harness's rule).

## 7. Prior work and what looks new

Each piece exists: MemGPT's queue with a recursive summary and a pressure warning; sleep-time compute and Letta's
background agents; Manus's append-only layout; llama.cpp's prefix reuse, slots and slot save and restore; SGLang's
RadixAttention; CacheBlend and KV compaction by attention matching; StreamingLLM; thinking while listening (SHANKS;
"Can Speech LLMs Think while Listening?"); truncation on interruption in Pipecat, LiveKit and OpenAI Realtime; ACON's
learned compression. Not found together: speech time as the budget for housekeeping on a local server, squashing at
the tail as a rule, a shadow slot swapped only when warm, and interruption markers as resumable state.

## 8. Open questions, and the first measurement

- How long are the gaps? Measure prefill rate on the target GPU against seconds of speech per reply; if B fits inside
  most replies, C is not needed.
- Does a second llama.cpp slot reuse the frozen header, or prefill it again? Does slot restore work on the current
  build (one report says it returned no cached tokens; hybrid and recurrent models have open cache bugs)?
- What should a note keep? Measure with recall probes on squashed turns.
- How well can a small classifier separate backchannels from barge-in on local audio?

First measurement: a scripted voice session on the user's machine (Qwen on llama.cpp, Kokoro), logging time to first
audio, prompt tokens processed vs reused per turn, and idle seconds per turn, for no squashing, A, and A + B.

## Sources (read 2026-12-17)

MemGPT (Packer et al., 2023); Sleep-time Compute (Lin et al., 2025); Letta docs, sleep-time agents; Manus, "Context
Engineering for AI Agents" (2025); cache-alignment-findings (GitHub, 2026); llama.cpp server README and discussion
#13606; SGLang (Zheng et al., 2023); CacheBlend (Yao et al., 2024); Fast KV Compaction via Attention Matching (Zweiger
et al., 2026); StreamingLLM (Xiao et al., 2023); SHANKS (Chiang et al., 2025); Can Speech LLMs Think while Listening?
(Shih et al., 2025); ACON (Kang et al., 2025); Pipecat docs, interruptions; LiveKit docs, adaptive interruption
handling; OpenAI Realtime API reference (`conversation.item.truncate`, `response.cancel`); Kokoro-FastAPI README;
Hugging Face, "The 4 Things Qwen-3's Chat Template Teaches Us"; LiveKit blog, "Using a transformer to improve end of
turn detection"; pipecat-ai/smart-turn README; TurnGPT (Ekstedt and Skantze, 2020).
