# Claude for your own programs, through your Claude Code

`Cascode.ClaudeServer` lets your own programs, on your own machine, use Claude through your own signed-in Claude Code, by OpenAI's
chat completions API. A model gateway can have it as one more provider. For each request it starts the real program, `claude -p`.

**It is for one person with their own subscription, for that person's ordinary use.** Offering it to others is not allowed:
Anthropic does not permit routing other people's requests through a subscription
([Legal and compliance](https://code.claude.com/docs/en/legal-and-compliance)). Anthropic's pages, as read on 2026-12-25, do not
mention such a wrapper either way.

## Start it

You need [Claude Code](https://code.claude.com/docs) (checked with 2.1.358) and to be signed in: run `claude` once, or set
`CLAUDE_CODE_OAUTH_TOKEN` to what `claude setup-token` gives you. The second is the simpler one in a container. In this repository:

```sh
export CLAUDE_SERVER_KEY=$(openssl rand -hex 24)     # what your programs give as their API key
mix run examples/claude_server.exs
```

Once the library is compiled, Elixir alone will do: `elixir -pa _build/dev/lib/cascode/ebin examples/claude_server.exs`. In a
program of your own it is a child of a supervisor: `{Cascode.ClaudeServer, key: fn -> System.fetch_env!("CLAUDE_SERVER_KEY") end}`.

| Variable | Default | |
| - | - | - |
| `CLAUDE_SERVER_KEY` | none; it does not start without | 16 characters or more. Each caller gives it as `authorization: Bearer KEY` |
| `CLAUDE_SERVER_IP` | `127.0.0.1` | the IPv4 address it listens on; `0.0.0.0` in a container whose network only your own programs are in |
| `CLAUDE_SERVER_PORT` | `8130` | |
| `CLAUDE_SERVER_MODELS` | `claude-haiku-5-5,claude-sonnet-5-6,claude-opus-5-6` | the models that may be asked for |
| `CLAUDE_SERVER_RUNS` | `2` | how many run at once; one more is refused with 429 |
| `CLAUDE_SERVER_SECONDS` | `600` | how long one may take |
| `CLAUDE_SERVER_EFFORT` | Claude Code's own | `low` to `max`, for a request without `reasoning_effort` |
| `CLAUDE_SERVER_PROGRAM` | `claude` | the program, by name or path |

## What it does

- `GET /v1/models`, `POST /v1/chat/completions` (streamed or whole) and, without a key, `GET /health`.
- **Messages.** System messages replace Claude Code's own prompt. Earlier turns, calls of tools and their results are given as turns.
  Images are taken as `data:` URLs.
- **Tools.** Claude is told of the request's tools and calls them as its own; the calls go back to the caller as `tool_calls` and the
  run ends there. Nothing runs here. Their results come with the next request, as `tool` messages.
- **`response_format`** with a JSON schema is Claude Code's `--json-schema`. The answer comes in one piece.
- **Usage** has the tokens in, out, cached and thought.
- **Errors.** 429 when the subscription's limit is used up, with the time it is free again and `retry-after` when Claude Code says it; 503
  when Claude Code is not signed in or Claude is overloaded; 504 past the time; 400, 401 and 404 as usual.
- A client that goes away stops its run and all that the run started.

What differs from OpenAI's API:

- `temperature`, `top_p`, `seed` and other fields that Claude Code has no flag for are ignored. `n` above 1 and `stop` are refused.
- `max_tokens` counts Claude's thinking too, so a small one may leave no answer (`finish_reason` is then `length`). Thinking
  cannot be turned off on these models: `reasoning_effort` `none` and `minimal` mean `low`.
- `tool_choice` `required`, or one named tool, is asked of Claude in words, since Claude Code has no flag for it.
- Claude Code cuts a tool's description after about 4,000 characters.
- Claude Code adds a few hundred tokens of its own: that it is an agent, the system, an empty working folder, the date.

## What is kept from whom

`claude` gets no built-in tool, setting, `CLAUDE.md`, memory, plugin or MCP server of yours, keeps no session, and reads no file that a
message names with `@`. It alone reads the sign-in: the server leaves `CLAUDE_CODE_OAUTH_TOKEN` in the environment for it and removes
all other variables but a short list. `ANTHROPIC_API_KEY` is one of those removed, so that it is the subscription which is used.
Prompts are in files and pipes of the run, not in arguments; a JSON schema is an argument, which others on the machine can see.
The log has the model, the result, the tokens and the time, and never what was asked or answered.

What you ask goes to Anthropic. A gateway should not offer this provider for what must stay on your machine.

If the server is killed at once (`kill -9`), a run under way ends its answer before it stops.

## Measured

On 2026-12-25 with Claude Haiku 5.5, from one desktop machine:

- 20 requests with four tools (remember, recall, read a file, search the web), half of them streamed; 6 needed no tool, 9 one call and 5 two. All
  20 had the right calls and arguments.
- The first word came after 0.56 to 0.68 s (5 short requests), with four tools after 0.62 to 0.77 s (5). About 0.1 s of it is Claude Code's start.
- Of a conversation that begins with one long message, the next request but one read 94 % from the cache. Where the long message was a later one,
  the next request read nothing from it. Why was not found.

## How the turns go in

They go in as `--input-format stream-json`, not as one written-out transcript: Claude then has them as turns, with calls and results in their
own form. Two things were found by trying with 2.1.358, and are not in Anthropic's pages: it takes `assistant` lines, and it keeps the order only when
each message of the user waits for the `result` of the one before. Sent all at once, earlier messages end up behind later answers. **Try a
conversation of three turns again when you change the version of Claude Code.**
