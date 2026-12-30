# Thinking between the turns

`Cascode.Between` lets the model that talks also think, in the time when nobody speaks. It needs one [llama.cpp](https://github.com/ggml-org/llama.cpp) server with two slots and nothing
else, and it was made for small local models: the numbers here are from Gemma 4 26B-A4B (4 bits) on one card of 8 GB from 2016, with 28 of its layers' experts on the processor.

## What happens

```text
message ──► reply ──► silence
              │          │  a condition was met, so a question waits
              │          ▼
              │       the question is asked after the talk, in the same slot       ──► event: answer
              │          │  one after the other                                    ──► event: a note, or something to do
              │          ▼
              │       what was thought is dropped from the slot
              ▼
next message ──► the thought ends at once, and goes on in the next silence
```

When a reply is out, the server still holds all of the talk, read and ready. A question at its end costs only its own few words to read, and the model answers it with everything that was said in
view. Then the slot goes back to the end of the talk. What was thought is never part of it, so the next reply cannot be led astray by it; only its events have an effect, and your program decides which.

`mix run examples/between.exs URL --play` shows it with a written talk. From one run, with what the model thought in brackets:

```text
you: No, I meant the boards for the floor, not the roof.
it (first word after 1070 ms): Got it, floor boards instead of roof ones. I'll check the prices for those later!

you: Ha, listen to that dog next door!
it (first word after 930 ms): He's really going for it, isn't he? Sounds like he's got something to say!
    [corrected, mistake: I thought they meant the roof boards, but they meant the floor. I'll look up the price of oak floor boards.]

you: Anyway, Tom still has my good saw. I have to get it back before the weekend.
it (first word after 1272 ms): You'd better get it back before you start building! Do you think you'll see him today?
    [promised, said: I said I would look up the price of oak floor boards.]
    [promised, left: I have not looked them up yet.]
    [WANTS TO look up: price of oak floor boards]
    [told, learned: New to me is that Ade is coming on Friday to help with the shed. She lives in Leeds.]
    [told, kind: person]
    [NOTE: Ade is coming on Friday to help with the shed. She lives in Leeds.]
```

## What it costs

`mix run scripts/between_times.exs URL`, one run, five replies each, the time from the message to the first word:

| Between the messages | in the middle | all |
| --- | --- | --- |
| nothing | 817 ms | 792 to 870 |
| thinking, until it is spoken to | 626 ms | 532 to 959 |

An earlier run gave 819 and 816. So it costs nothing that can be seen; whether it even gains something, two runs cannot say. A question takes 1 to 3 seconds. The model writes some 23 tokens a second there.

## A talk that never gets too long

From `tidy` tokens on, and only when it is quiet, the talk is made shorter: the questions with `"on": "leaving"` are asked over what is about to go, the shorter talk is read in the other slot, and the two change
places. In the same script a talk loses its first four exchanges:

```text
carried: "I said I would look up the cost of oak boards." "They told me that Ade is coming on Friday to help with the shed."
Who is coming to help me, and when?     -> Ade is coming on Friday.
What did you want to look up for me?    -> The cost of oak boards.
```

**The other way is to let the text slide** in one slot ([StreamingLLM](https://arxiv.org/abs/2309.17453)): the oldest is cut out behind a fixed beginning and nothing is read again. We tried it, and it works: 1 token to
read in place of all, 0.33 s, and 26 of 26 facts known, as many as with a talk read from its start (18 to 20 s). It is not what this module does, because of its price with models such as Gemma. Most of their layers
look back only a short way and keep only that. To slide, llama.cpp needs them to keep everything (`--swa-full`), which is about 200 KiB for each token in place of 20:

| Gemma 4 26B-A4B on 8 GB | longest talk | tokens a second |
| --- | --- | --- |
| as here | 32,768 | 26 |
| sliding, cache in 8 bits | 12,288 | 21 |
| sliding, cache in 16 bits | 8,192 | 25 |

With a model whose layers all look back the whole way it costs no memory, and is worth another look.

## How to word a question

The questions are data ([the ones that come with it](../priv/between/questions.json)); `Cascode.Between.Question` says what each field does. What we found on the way, with one model and small samples of 4 to 12 each, so take
it as a place to begin:

- **A question from outside is mostly answered with "none".** A card to fill in, in which "nothing" was allowed, found 0 of 6 promises. The same asked as the start of the model's own thought, with the first words of the answer
  written for it (`"start": "I said"`), found 4 of 5.
- **Call back first, judge after.** "Which things did I say I would do?" and then "Which of those did I do?" is better than both in one.
- **Narrow, one thing at a time.** "What is still open, or matters later?" gave "Still open is the film". "Which things did they ask me for?" and "Who did they tell me about, and what are they going to do on which day?" gave all of it.
- **Over the talk as it was.** A question that waited while the talk went on was answered with what was said last, also when it quoted the message it was about. So it is asked over the talk up to that message, which is the
  beginning of what the slot holds already.
- **Sort in an empty slot.** Whether a line is a fact or a passing mood needs nothing of the talk, and the talk leads the model astray. `blank` asks that alone.
- **Trust no name that was not said.** A small model takes things out of its own instructions for things that were said. A note with a name or a figure that nobody mentioned is dropped, and so is a wish that is not about the talk.

It still gets things wrong. In one of these runs it noted that a saw belonged to the person who had borrowed it. Notes are what a small model understood, not facts; show them to the person they are about.

## What it does not do

- It does not act. `between.do` is a wish: your program, or a rule of a session, does it or not. What sends, spends or deletes should wait for a person's yes, as everywhere in Cascode.
- It does not judge itself. No question asks whether an answer was good.
- It writes nothing to a disk or a ledger. A session that gets its events (`:to`) keeps them as it keeps any event.
- It has been tried with one model, by text, with written talks and one real one. There is no comparison yet of an agent with it and without it over weeks, which is what would show what it is good for.
