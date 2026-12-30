# A talk in the terminal with a model that thinks between the turns (Cascode.Between), on one llama.cpp server with two slots:
#
#     llama-server -m MODEL.gguf --parallel 2 --kv-unified -c 16384 --port 8080
#     mix run examples/between.exs http://127.0.0.1:8080            # you talk; an empty line ends it
#     mix run examples/between.exs http://127.0.0.1:8080 --play     # a talk that is written here, some seconds of silence after each line
#
# What it thinks is printed in brackets as it comes. Nothing is kept, and nothing that it wants to do is done.
alias Cascode.{Between, Slot, Talk}

{url, play?} =
  case System.argv() do
    ["http" <> _ = url | more] -> {String.trim_trailing(url, "/"), "--play" in more}
    _ -> raise "usage: mix run examples/between.exs URL [--play]"
  end

how =
  case Slot.how(url) do
    {:ok, how} -> Map.put(how, "sampling", %{"temperature" => 0.2, "top_p" => 0.95})
    {:error, why} -> raise "no llama.cpp server answers at #{url}: #{inspect(why)}"
  end

front = """
You are a friend of the person you talk to, on the phone. One or two short sentences, plain words, no lists. You can look things up later, when it is quiet; \
when you want to, say so.\
"""

{:ok, between} =
  Between.start_link(
    slots: for(id <- [0, 1], do: %Slot{url: url, how: how, id: id}),
    talk: Talk.new(how, front),
    questions: Application.app_dir(:cascode, "priv/between/questions.json"),
    # small, so that it can be seen here
    tidy: 300,
    stay: 3
  )

# prints what comes of the silence
spawn_link(fn ->
  :ok = Between.subscribe(between)

  show = fn show ->
    receive do
      {Between, _, %{"type" => type, "data" => data}} ->
        case type do
          "between.answer" -> IO.puts("    [#{data["question"]}, #{data["as"]}: #{data["answer"]}]")
          "between.note" -> IO.puts("    [NOTE: #{data["note"]}]")
          "between.do" -> IO.puts("    [WANTS TO #{data["do"]}: #{data["about"]}]")
          "between.shorter" -> IO.puts("    [the talk was #{data["was"]} tokens and is about #{data["is"]}]")
        end
    end

    show.(show)
  end

  show.(show)
end)

say = fn text ->
  began = System.monotonic_time(:millisecond)
  {slot, prompt} = Between.begin(between, text)

  {:ok, {reply, first}, size} =
    Slot.stream(slot, prompt, [n_predict: 80], {"", nil}, fn piece, {said, first} ->
      {said <> piece, first || System.monotonic_time(:millisecond) - began}
    end)

  :ok = Between.turn(between, text, String.trim(reply), size)
  IO.puts("it (first word after #{first} ms): #{String.trim(reply)}")
end

if play? do
  for {line, seconds} <- [
        {"Morning! I have finally started on the shed, it gets a green roof.", 9},
        {"My sister Ade is coming on Friday to help me with it. She lives in Leeds.", 9},
        {"Can you find out what oak boards cost these days?", 8},
        {"No, I meant the boards for the floor, not the roof.", 1},
        {"Ha, listen to that dog next door!", 9},
        {"Anyway, Tom still has my good saw. I have to get it back before the weekend.", 14},
        {"So what did I still have to do for the shed?", 3}
      ] do
    IO.puts("\nyou: #{line}")
    say.(line)
    Process.sleep(seconds * 1000)
  end
else
  Stream.repeatedly(fn -> IO.gets("you: ") end)
  |> Stream.map(&if(is_binary(&1), do: String.trim(&1), else: ""))
  |> Stream.take_while(&(&1 != ""))
  |> Enum.each(say)
end
