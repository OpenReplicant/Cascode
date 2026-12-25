defmodule Cascode.SourceFilesTest do
  use ExUnit.Case, async: true
  alias Cascode.{Ledger, Session}
  alias Cascode.Source.Files

  @moduletag :tmp_dir

  setup ctx do
    dir = Path.join(ctx.tmp_dir, "inbox")
    File.mkdir_p!(dir)
    path = Path.join(ctx.tmp_dir, "ledger.jsonl")
    %{dir: dir, path: path, name: :"files#{System.unique_integer([:positive])}"}
  end

  defp session(ctx, own \\ []) do
    start_supervised!(
      {Session, [name: ctx.name, loop: [ledger_path: ctx.path, tiers: [{Cascode.Tier.Abstain, []}]]] ++ own},
      id: :session
    )
  end

  defp follow(ctx, path, own \\ []),
    do:
      start_supervised!({Files, [session: ctx.name, source: "in", path: path, every: 20, ledger: ctx.path] ++ own},
        id: :files
      )

  defp events(ctx),
    do:
      for(
        %{"entry" => %{"kind" => "event", "event" => e}} <- Ledger.read(ctx.path),
        do: {String.replace_prefix(e["type"], "file.", ""), e["subject"] || e["data"]["line"]}
      )

  defp until(ctx, want, tries \\ 300) do
    got = events(ctx)

    cond do
      got == want -> :ok
      tries == 0 -> flunk("#{inspect(got)} is not #{inspect(want)}")
      true -> Process.sleep(10) && until(ctx, want, tries - 1)
    end
  end

  test "a folder's files are told of, those that lie there first, and nothing outside it", ctx do
    outside = Path.join(ctx.tmp_dir, "secret.txt")
    File.write!(outside, "made-up secret")
    File.write!(Path.join(ctx.dir, "a.txt"), "héllo")
    File.write!(Path.join(ctx.dir, ".hidden"), "x")
    File.write!(Path.join(ctx.dir, "pic.png"), <<137, 80, 78, 71, 0, 255, 254>>)
    File.mkdir!(Path.join(ctx.dir, "deeper"))
    File.ln_s!(outside, Path.join(ctx.dir, "link.txt"))
    session(ctx)
    follow(ctx, ctx.dir, text: 4)
    until(ctx, [{"added", "a.txt"}, {"added", "pic.png"}])
    [a, pic] = for %{"entry" => %{"kind" => "event", "event" => e}} <- Ledger.read(ctx.path), do: e["data"]
    assert a == %{"bytes" => 6, "text" => "héll"}
    assert pic == %{"bytes" => 7}
    refute File.read!(ctx.path) =~ "made-up"

    File.write!(Path.join(ctx.dir, "a.txt"), "hello again")
    until(ctx, [{"added", "a.txt"}, {"added", "pic.png"}, {"changed", "a.txt"}])

    # what happened while it was down is told once, and what was told is not told again
    stop_supervised!(:files)
    File.rm!(Path.join(ctx.dir, "pic.png"))
    File.write!(Path.join(ctx.dir, "b.txt"), "b")
    follow(ctx, ctx.dir, text: 4)

    until(ctx, [
      {"added", "a.txt"},
      {"added", "pic.png"},
      {"changed", "a.txt"},
      {"removed", "pic.png"},
      {"added", "b.txt"}
    ])

    Process.sleep(100)
    assert length(events(ctx)) == 5
  end

  test "a file's lines are told of from its end, through a restart and when it is begun again", ctx do
    log = Path.join(ctx.tmp_dir, "app.log")
    File.write!(log, "old\n")
    session(ctx)
    follow(ctx, log, matches: "ERROR|old")
    Process.sleep(60)
    File.write!(log, "ERROR one\r\nfine\nERROR tw", [:append])
    until(ctx, [{"line", "ERROR one"}])
    File.write!(log, "o\nERROR \xff\n", [:append])
    until(ctx, [{"line", "ERROR one"}, {"line", "ERROR two"}, {"line", "ERROR �"}])

    stop_supervised!(:files)
    File.write!(log, "ERROR three\n", [:append])
    follow(ctx, log, matches: "ERROR|old")
    until(ctx, [{"line", "ERROR one"}, {"line", "ERROR two"}, {"line", "ERROR �"}, {"line", "ERROR three"}])

    # another file under the same name is read from its start
    File.rename!(log, log <> ".1")
    File.write!(log, "ERROR new\n")

    until(ctx, [
      {"line", "ERROR one"},
      {"line", "ERROR two"},
      {"line", "ERROR �"},
      {"line", "ERROR three"},
      {"line", "ERROR new"}
    ])
  end

  test "what the session does not take now is told later, in order", ctx do
    log = Path.join(ctx.tmp_dir, "app.log")
    session(ctx, limit: {2, 300})
    follow(ctx, log)
    Process.sleep(40)
    File.write!(log, Enum.map(1..5, &"line #{&1}\n"))
    until(ctx, for(n <- 1..5, do: {"line", "line #{n}"}))
  end
end
