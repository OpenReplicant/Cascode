defmodule Cascode.ClaudeServer.Chat do
  @moduledoc """
  OpenAI's chat completions on one side, the lines that `claude -p --input-format stream-json` takes on the other. For
  `Cascode.ClaudeServer`; nothing here starts or sends anything.
  """
  alias Cascode.JSON

  # the name of the server that Claude Code is told of the request's tools by, and so the start of their names
  @prefix "mcp__t__"
  def prefix, do: @prefix

  # Claude's models of today cannot be told not to think; `low` is the least
  @efforts Map.merge(%{"none" => "low", "minimal" => "low"}, Map.new(~w(low medium high xhigh max), &{&1, &1}))
  # the longest argument Linux gives a program is 128 KiB
  @schema_bytes 120_000

  @doc """
  Reads a request: `{:ok, ask}` or `{:error, {status, code, words}}`. `ask.lines` are the turns, one line each, the last
  one of the user.
  """
  def read(body, models, effort) do
    case JSON.decode(body) do
      {:ok, %{} = request} -> {:ok, ask(request, models, effort)}
      _ -> refuse("The body is not a JSON object.")
    end
  rescue
    # a list where a text belongs, and the like
    _ -> {:error, {400, "invalid_request", "The request is not formed as OpenAI's API has it."}}
  catch
    {:refuse, why} -> {:error, why}
  end

  defp ask(request, models, effort) do
    model = request["model"]

    model in models ||
      refuse(404, "model_not_found", "There is no such model here. There is: #{Enum.join(models, ", ")}.")

    messages = request["messages"]
    (is_list(messages) and Enum.all?(messages, &is_map/1)) || refuse("`messages` must be a list of messages.")
    request["n"] in [nil, 1] || refuse("`n` can only be 1.")
    request["stop"] in [nil, []] || refuse("`stop` is not supported.")

    {system, turns} = Enum.split_with(messages, &(&1["role"] in ["system", "developer"]))
    choice = request["tool_choice"]
    {tools, must} = tools(request["tools"] || [], choice)

    %{
      model: model,
      system: system |> Enum.map(&text(&1["content"])) |> Enum.concat(must) |> Enum.join("\n\n"),
      lines: lines(turns),
      tools: tools,
      one_call: request["parallel_tool_calls"] == false,
      schema: schema(request["response_format"]),
      effort: effort(request["reasoning_effort"], effort),
      most: most(request["max_completion_tokens"] || request["max_tokens"]),
      stream: request["stream"] == true,
      usage: is_map(request["stream_options"]) and request["stream_options"]["include_usage"] == true
    }
  end

  defp effort(nil, default), do: default
  defp effort(said, _) when is_map_key(@efforts, said), do: @efforts[said]
  defp effort(_, _), do: refuse("`reasoning_effort` is one of none, minimal, low, medium, high, xhigh and max.")

  defp most(nil), do: nil
  defp most(n) when is_integer(n) and n > 0, do: n
  defp most(_), do: refuse("`max_tokens` must be a number above 0.")

  defp schema(%{"type" => "json_schema", "json_schema" => %{"schema" => %{} = schema}}) do
    byte_size(JSON.encode!(schema)) <= @schema_bytes || refuse("The JSON schema is longer than #{@schema_bytes} bytes.")
    schema
  end

  defp schema(%{"type" => "json_object"}), do: %{"type" => "object"}
  defp schema(format) when format in [nil, %{"type" => "text"}], do: nil
  defp schema(_), do: refuse("`response_format` is text, json_object or json_schema with a schema.")

  # Claude Code has no flag that makes Claude call a tool, so a call that must be made is asked for in words
  defp tools(tools, choice) do
    is_list(tools) || refuse("`tools` must be a list.")
    tools = Enum.map(tools, &tool/1)

    case choice do
      "none" ->
        {[], []}

      "required" ->
        {tools, ["Answer by calling one or more of your tools, and with nothing else."]}

      %{"function" => %{"name" => name}} ->
        named = Enum.filter(tools, &(&1["name"] == name))
        named != [] || refuse("`tool_choice` names a tool that is not in `tools`.")
        {named, ["Answer by calling your tool, and with nothing else."]}

      auto when auto in [nil, "auto"] ->
        {tools, []}

      _ ->
        refuse("`tool_choice` is auto, none, required or one function.")
    end
  end

  defp tool(%{"type" => "function", "function" => %{"name" => name} = f}) do
    name?(name) || refuse("A tool's name has letters, digits, _ and - only, 64 at most.")
    schema = f["parameters"] || %{}
    is_map(schema) || refuse("The `parameters` of #{name} are not a JSON schema.")
    schema = Map.merge(%{"type" => "object", "properties" => %{}}, schema)
    %{"name" => name, "description" => f["description"] || "", "inputSchema" => schema}
  end

  defp tool(_), do: refuse("Only tools of the type function are supported.")

  defp name?(name), do: is_binary(name) and name =~ ~r/\A[a-zA-Z0-9_-]{1,64}\z/

  # ---- the turns

  # Calls get numbers of our own: a caller may use an id twice, or one that Claude's API refuses.
  defp lines(turns) do
    {lines, open, _} = Enum.reduce(gathered(turns), {[], %{}, 0}, &line/2)
    open == %{} || refuse("A tool call has no message with its result.")
    match?([%{"type" => "user"} | _], lines) || refuse("The last message must be of the user or a tool.")
    [last | before] = lines
    # what is before is only put into the conversation, and the last is what Claude answers
    Enum.reverse(Enum.map(before, &quiet/1), [marked(last)])
  end

  # results of tools that follow each other belong into one message
  defp gathered(turns) do
    turns
    |> Enum.chunk_by(&(&1["role"] == "tool"))
    |> Enum.flat_map(fn
      [%{"role" => "tool"} | _] = results -> [{:results, results}]
      others -> others
    end)
  end

  defp line({:results, results}, {lines, open, n}) do
    {blocks, open} =
      Enum.map_reduce(results, open, fn result, open ->
        {id, open} = Map.pop(open, result["tool_call_id"])
        id || refuse("A tool's message answers no call of the message before it.")
        {%{"type" => "tool_result", "tool_use_id" => id, "content" => blocks(result["content"])}, open}
      end)

    {[user(blocks) | lines], open, n}
  end

  defp line(_, {_, open, _}) when open != %{}, do: refuse("A tool call has no message with its result.")

  defp line(%{"role" => "user"} = message, {lines, open, n}) do
    blocks = blocks(message["content"])
    blocks != [] || refuse("A message of the user is empty.")
    {[user(blocks) | lines], open, n}
  end

  defp line(%{"role" => "assistant"} = message, {lines, _, n}) do
    calls = message["tool_calls"] || []
    is_list(calls) || refuse("`tool_calls` must be a list.")

    {uses, {open, n}} =
      Enum.map_reduce(calls, {%{}, n}, fn call, {open, n} ->
        id = "toolu_#{n}"
        {called(call, id), {Map.put(open, call["id"], id), n + 1}}
      end)

    case blocks(message["content"]) ++ uses do
      [] -> {lines, open, n}
      blocks -> {[assistant(blocks) | lines], open, n}
    end
  end

  defp line(_, _), do: refuse("A message's role is system, developer, user, assistant or tool.")

  defp called(%{"id" => _, "function" => %{"name" => name} = f}, id) do
    name?(name) || refuse("A tool call has no proper name.")

    case JSON.decode(if f["arguments"] in [nil, ""], do: "{}", else: f["arguments"]) do
      {:ok, %{} = input} -> %{"type" => "tool_use", "id" => id, "name" => @prefix <> name, "input" => input}
      _ -> refuse("The arguments of a call of #{name} are not a JSON object.")
    end
  end

  defp called(_, _), do: refuse("A tool call needs an id and a function.")

  # `client_composed`: the text goes as it is; `@path` reads no file and `/word` is no command
  defp user(blocks) do
    message = %{"role" => "user", "content" => blocks}
    %{"type" => "user", "message" => message, "parent_tool_use_id" => nil, "client_composed" => true}
  end

  defp assistant(blocks) do
    message = %{"role" => "assistant", "content" => blocks}
    %{"type" => "assistant", "message" => message, "parent_tool_use_id" => nil}
  end

  defp quiet(%{"type" => "user"} = line), do: Map.put(line, "shouldQuery", false)
  defp quiet(line), do: line

  # the next request begins with the same messages, and reads them from the cache up to this mark
  defp marked(line) do
    update_in(line, ["message", "content"], fn blocks ->
      List.update_at(blocks, -1, &Map.put(&1, "cache_control", %{"type" => "ephemeral"}))
    end)
  end

  defp blocks(content) when content in [nil, ""], do: []
  defp blocks(content) when is_binary(content), do: [%{"type" => "text", "text" => content}]
  defp blocks(parts) when is_list(parts), do: Enum.flat_map(parts, &block/1)
  defp blocks(_), do: refuse("A message's content is text or a list of parts.")

  defp block(%{"type" => "text", "text" => text}), do: blocks(text)

  defp block(%{"type" => "image_url", "image_url" => %{"url" => "data:" <> data}}) do
    case Regex.run(~r/\A(image\/(?:png|jpeg|gif|webp));base64,(.+)\z/s, data) do
      [_, type, data] ->
        [%{"type" => "image", "source" => %{"type" => "base64", "media_type" => type, "data" => data}}]

      _ ->
        refuse("An image is a data: URL of a png, jpeg, gif or webp in base64.")
    end
  end

  defp block(_), do: refuse("A part of a message is text, or an image as a data: URL.")

  defp text(content) do
    Enum.map_join(blocks(content), "\n", &(&1["text"] || refuse("A system message is text only.")))
  end

  defp refuse(words), do: refuse(400, "invalid_request", words)
  defp refuse(status, code, words), do: throw({:refuse, {status, code, words}})

  # ---- the answer

  @doc "One part of a streamed answer; the first says whose it is. `nil` for the first, else `true`."
  def chunk(id, ask, event, begun) do
    delta =
      case event do
        {:text, text} -> %{"content" => text}
        {:call, n, call, name} -> call(n, %{"id" => call, "type" => "function"}, %{"name" => name, "arguments" => ""})
        {:arguments, n, part} -> call(n, %{}, %{"arguments" => part})
        {:finish, _} -> %{}
      end

    delta = if begun, do: delta, else: Map.merge(%{"role" => "assistant", "content" => ""}, delta)
    finish = with {:finish, reason} <- event, do: reason
    choice = %{"index" => 0, "delta" => delta, "finish_reason" => if(is_binary(finish), do: finish)}
    Map.put(about(id, ask, "chat.completion.chunk"), "choices", [choice])
  end

  defp call(n, call, function), do: %{"tool_calls" => [Map.merge(call, %{"index" => n, "function" => function})]}

  def usage_chunk(id, ask, usage),
    do: Map.merge(about(id, ask, "chat.completion.chunk"), %{"choices" => [], "usage" => usage(usage)})

  @doc "A whole answer."
  def whole(id, ask, answer) do
    calls =
      for c <- answer.calls,
          do: %{"id" => c.id, "type" => "function", "function" => %{"name" => c.name, "arguments" => c.arguments}}

    message = %{"role" => "assistant", "content" => if(answer.text == "" and calls != [], do: nil, else: answer.text)}
    message = if calls == [], do: message, else: Map.put(message, "tool_calls", calls)
    choice = %{"index" => 0, "message" => message, "finish_reason" => answer.finish}
    Map.merge(about(id, ask, "chat.completion"), %{"choices" => [choice], "usage" => usage(answer.usage)})
  end

  defp about(id, ask, object),
    do: %{"id" => id, "object" => object, "created" => System.os_time(:second), "model" => ask.model}

  defp usage(u) do
    %{
      "prompt_tokens" => u.prompt,
      "completion_tokens" => u.completion,
      "total_tokens" => u.prompt + u.completion,
      "prompt_tokens_details" => %{"cached_tokens" => u.cached},
      "completion_tokens_details" => %{"reasoning_tokens" => u.thinking}
    }
  end

  @doc "An error: `{status, code, words}`, with the seconds to wait when they are known."
  def error(why) do
    type = if elem(why, 0) in [400, 401, 404], do: "invalid_request_error", else: "server_error"
    type = if elem(why, 0) == 429, do: "rate_limit_error", else: type
    %{"error" => %{"message" => elem(why, 2), "type" => type, "code" => elem(why, 1), "param" => nil}}
  end
end
