# What thinking between the turns costs the next reply, and whether a talk that was made shorter still has what was open. The numbers are in docs/between.md.
#
#     mix run scripts/between_times.exs http://127.0.0.1:8080        # about a minute; a llama.cpp server with two slots
alias Cascode.{Between, Slot, Talk}
[url] = System.argv()
{:ok, how} = Slot.how(url)
how = Map.put(how, "sampling", %{"temperature" => 0.0})
slots = for id <- [0, 1], do: %Slot{url: url, how: how, id: id}
front = "You are a friend of the person you talk to, on the phone. One short sentence, plain words."
all = :cascode |> Application.app_dir("priv/between/questions.json") |> File.read!() |> Cascode.JSON.decode!()

start = fn questions, opts ->
  {:ok, b} = Between.start_link([slots: slots, talk: Talk.new(how, front), questions: questions] ++ opts)
  Between.subscribe(b)
  b
end

say = fn b, text ->
  began = System.monotonic_time(:millisecond)
  {slot, prompt} = Between.begin(b, text)

  {:ok, {reply, first}, size} =
    Slot.stream(slot, prompt, [n_predict: 40], {"", nil}, fn piece, {said, first} ->
      {said <> piece, first || System.monotonic_time(:millisecond) - began}
    end)

  :ok = Between.turn(b, text, String.trim(reply), size)
  {first, reply, size}
end

lines = [
  "Morning! I have finally started on the shed, it gets a green roof.",
  "My sister Ade is coming on Friday to help me with it.",
  "Can you find out what oak boards cost these days?",
  "The dog next door is loud again today, I can hardly think.",
  "Tom still has my good saw, I have to get it back before the weekend.",
  "I had porridge for breakfast and it was far too hot."
]

for {name, questions, silence} <- [{"no questions", [], 500}, {"thinking until it is spoken to", Enum.map(all, &Map.put(&1, "after_seconds", 0)), 3_500}] do
  b = start.(questions, tidy: 100_000)

  [_ | times] =
    for line <- lines do
      {first, _, _} = say.(b, line)
      Process.sleep(silence)
      first
    end

  IO.puts("#{name}: first word after #{Enum.join(times, ", ")} ms, in the middle #{times |> Enum.sort() |> Enum.at(2)}")
  GenServer.stop(b)
end

flush = fn flush -> receive(do: (_ -> flush.(flush)), after: (0 -> :ok)) end
flush.(flush)

b = start.(Enum.filter(all, &(&1["name"] == "leaving")), tidy: 200, stay: 2)
for {line, i} <- Enum.with_index(lines), do: :ok = Between.turn(b, line, Enum.at(["Oh, nice!", "Good.", "I will look it up later.", "Poor you.", "Do that.", "Ouch."], i), 60 * (i + 1))

receive do
  {Between, _, %{"type" => "between.shorter", "data" => data}} -> IO.puts("shorter: #{inspect(data)}")
after
  20_000 -> IO.puts("it was not made shorter")
end

for ask <- ["Who is coming to help me, and when?", "What did you want to look up for me?"] do
  {first, reply, size} = say.(b, ask)
  IO.puts("#{ask} -> #{String.trim(reply)} (first word after #{first} ms, #{size} tokens)")
end
