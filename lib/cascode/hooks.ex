defmodule Cascode.Hooks do
  @moduledoc """
  Places in the loop where something else can watch, or say no. They are named as Claude Code names its hooks where the
  meaning is the same, and are the same whatever runs System 2's loop.

      Cascode.new(ledger_path: path, tiers: tiers,
                  hooks: [{:all, pid}, {"PreToolUse", fn e -> if e["tool"] == "note", do: {:block, "read-only"}, else: :ok end}])

  | Event | When | Holds, besides `"event"` |
  | --- | --- | --- |
  | `UserPromptSubmit` * | an input arrives | `input` |
  | `PreTier` * | a tier is about to be asked; for `system2` this is the escalation | `input`, `tier` |
  | `PostTier` | it has answered or abstained | `input`, `tier`, `action` (`nil`: it abstained), `confidence`, `by` |
  | `PostDecision` | the decision is in the ledger | the ledger's entry and its `seq` |
  | `PostOutcome` | what came of a decision is in the ledger | `decision` (its `seq`), `outcome` |
  | `PostTeach` | an answer that was said to be right is in the ledger, and the tiers have it | `input`, `answer`, `source`, and the `decision` it is about, if any |
  | `SessionStart` *, `SubagentStart` * | a run of System 2, or of a sub-agent, starts | the `run` entry and its `run` number |
  | `PreModelCall` * | a request is about to leave, as it will be sent | `run`, `request` |
  | `ModelText` | more of a reply has come in, a few times a second, to show while it is written (with `System2.Loop`) | `run`, `text`: all of it so far |
  | `PostModelCall` | the reply is in | `run`, the reply |
  | `PreToolUse` * | one of Cascode's tools is about to run | `run`, `tool`, `arguments`, and `untrusted`, from where the run has read text by strangers, if it has |
  | `PostToolUse`, `PostToolUseFailure` | it has run | `run`, `tool`, `arguments`, `result`, `ledger` (the step's number) |
  | `SessionEnd`, `SubagentStop` | the run has ended | the `run_end` entry |

  A hook is `{event, pid}` or `{event, function}`, and `:all` in place of the event is all of them.

  - **A process watches.** It gets `{:cascode, event}` as a message, so it can neither slow the loop nor stop it, whatever
    becomes of it.
  - **A function guards**, at the events marked *. It is given the event and returns `:ok` or `{:block, reason}`. It
    can only say no: it cannot change an input, a request or an answer, so it cannot loosen a cap or the privacy check,
    which hold whatever it says. One that crashes, or returns anything else, has said no. Every block is in the ledger
    (`"kind" => "blocked"`, the event and the reason).

  - **A trace** is `{:trace, name or pid}` of a `Cascode.Trace`: how long each part took, without what was in it.

  What a block does: the input gets no answer (`UserPromptSubmit`); the tier is passed over (`PreTier`); the run or the
  sub-agent does not go on (`SessionStart`, `SubagentStart`, `PreModelCall`); the model is told its call was refused, and
  why (`PreToolUse`).

  System 2 has one guard of its own at `PreToolUse`, after yours: `Cascode.System2.Guard`.

  A tool found with `find_tools` is called through `use_tool`, with its own name among the arguments. A run that crashes
  has no `SessionEnd`; the tier's `PostTier` says why it abstained.

  Events hold what the loop works on, private or not (a run's say which, under `private`), so whoever sets a hook answers
  for where it goes. A harness's own tools are not Cascode's, and are only seen afterwards
  (`PostToolUse`, with the title it gives the call; `backend_tool` in the ledger).
  """

  @guarded ~w(UserPromptSubmit PreTier SessionStart SubagentStart PreModelCall PreToolUse)
  @watched ~w(PostTier PostDecision PostOutcome PostTeach ModelText PostModelCall PostToolUse PostToolUseFailure SessionEnd SubagentStop)

  @type t :: [{String.t() | :all, pid | (map -> :ok | {:block, String.t()})} | {:trace, pid | atom | tuple | struct}]

  @doc "Checks a list of hooks and returns it: an event that does not exist would never fire, and say nothing about it."
  @spec check!(t) :: t
  def check!(hooks) do
    for hook <- hooks do
      case hook do
        {:trace, to} when (is_atom(to) and to != nil) or is_pid(to) or is_tuple(to) or is_struct(to, Cascode.Trace) ->
          hook

        {e, pid} when is_pid(pid) and (e == :all or e in @guarded or e in @watched) ->
          hook

        {e, f} when is_function(f, 1) and (e == :all or e in @guarded) ->
          hook

        {e, f} when is_function(f, 1) and e in @watched ->
          raise ArgumentError, "#{e} is over: only a process can watch it"

        _ ->
          raise ArgumentError, "not a hook: #{inspect(hook)}"
      end
    end
  end

  @doc "Tells the watchers of `event`."
  @spec tell(t, String.t(), map) :: :ok
  def tell(hooks, event, about) when event in @watched, do: send_all(hooks, event, about)

  @doc "Tells the watchers of `event`, then asks its guards, in order: `:ok`, or the first `{:block, reason}`."
  @spec guard(t, String.t(), map) :: :ok | {:block, String.t()}
  def guard(hooks, event, about) when event in @guarded do
    send_all(hooks, event, about)

    Enum.find_value(hooks, :ok, fn
      {e, f} when is_function(f) and e in [:all, event] ->
        with :ok <- ask(f, Map.put(about, "event", event)), do: nil

      _ ->
        nil
    end)
  end

  @doc "The ledger's entry for a block."
  def blocked(event, reason), do: %{"kind" => "blocked", "event" => event, "reason" => reason}

  # a watcher on another machine that does not keep up is skipped, not waited for
  defp send_all(hooks, event, about) do
    for {e, pid} <- hooks, is_pid(pid), e in [:all, event] do
      :erlang.send(pid, {:cascode, Map.put(about, "event", event)}, [:nosuspend, :noconnect])
    end

    :ok
  end

  defp ask(f, about) do
    case f.(about) do
      :ok -> :ok
      {:block, reason} when is_binary(reason) -> {:block, reason}
      _ -> {:block, "a hook gave no answer"}
    end
  catch
    _, _ -> {:block, "a hook crashed"}
  end
end
