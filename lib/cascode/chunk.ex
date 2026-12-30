defmodule Cascode.Chunk do
  @moduledoc """
  A piece of something that works, with what can be turned on it: a line of code, a query, a prompt, a pattern of moves. Small enough to be put together with others, and plain data, so a person, a model
  or a search can write one.

      {"name": "wide pad", "role": "chords",
       "parameters": {"cut": [400, 3500, 1200]},
       "code": "n(\\"{chords}\\").s(\\"sawtooth\\").lpf({cut})"}

  - `role`: what it does, and so what it can take the place of;
  - `parameters`: each with its least, its most and its usual value;
  - `code`: a text in any language. `{cut}` is a value, `{cut:0}` the same as a whole number. A name that is no parameter, such as `{chords}`, is given by where it is used;
  - `from`: who wrote it, from what and when; `away`: true when it is not to be used any more. It may have more keys of your own.

  `faults/2` says what is wrong with the form. Whether the code may run, whether it does and whether it is any good are for the place it runs in: check, try, and then see what comes of it.
  """
  alias Cascode.JSON

  @hole ~r/\{([A-Za-z_]\w*)(:0)?\}/

  @doc """
  What is wrong with one, in sentences for whoever wrote it; `[]` when nothing is. `:given`: the names that the place gives, or `:any`; `:roles`: those there are.
  """
  def faults(chunk, opts \\ [])

  def faults(%{} = c, opts) do
    opts = Cascode.Options.validate!(opts, given: :any, roles: nil)
    parameters = c["parameters"] || %{}

    texts =
      for k <- ~w(name role code), not (is_binary(c[k]) and String.trim(c[k]) != ""), do: "it needs a #{k}, as a text"

    role =
      if opts[:roles] && is_binary(c["role"]) && c["role"] not in opts[:roles],
        do: ["there is no role #{c["role"]}; there are #{Enum.join(opts[:roles], ", ")}"],
        else: []

    if is_map(parameters),
      do:
        texts ++
          role ++
          ranges(parameters) ++
          if(is_binary(c["code"]), do: holes(c["code"], Map.keys(parameters), opts[:given]), else: []),
      else: texts ++ role ++ ["parameters are {\"name\": [least, most, usual]}"]
  end

  def faults(_, _), do: ["it is a JSON object"]

  defp ranges(parameters) do
    for {k, v} <- parameters, why = range(v), do: "#{k}: #{why}"
  end

  defp range([low, high, usual]) when is_number(low) and is_number(high) and is_number(usual) do
    cond do
      low >= high -> "the least has to be below the most"
      usual < low or usual > high -> "#{usual} is not between #{low} and #{high}"
      true -> nil
    end
  end

  defp range(_), do: "three numbers: least, most, usual"

  defp holes(code, names, given) do
    used = holes(code)
    unused = for k <- names, k not in used, do: "{#{k}} is not used in the code"

    unknown =
      if given == :any,
        do: [],
        else:
          for(
            k <- used,
            k not in names,
            k not in given,
            do: "{#{k}} is no parameter of it, and only #{Enum.map_join(given, ", ", &"{#{&1}}")} are given"
          )

    unused ++ unknown
  end

  @doc "The names in the braces of a text, each once."
  def holes(code), do: @hole |> Regex.scan(code) |> Enum.map(&Enum.at(&1, 1)) |> Enum.uniq()

  @doc "Its code with its values, and what the place gives. A name without a value stays as it is."
  def fill(chunk, values, given \\ %{}) do
    all = Map.merge(given, values)

    Regex.replace(@hole, chunk["code"], fn whole, name, whole? ->
      case all do
        %{^name => v} when is_number(v) and whole? == ":0" -> v |> round() |> to_string()
        %{^name => v} when is_float(v) -> v |> Float.round(3) |> to_string()
        %{^name => v} -> to_string(v)
        _ -> whole
      end
    end)
  end

  @doc "The values that it was written with."
  def usual(chunk), do: Map.new(chunk["parameters"] || %{}, fn {k, [_, _, usual]} -> {k, usual} end)

  @doc "Values around those, as far as `spread` (0.125) of each range as a standard deviation. It uses `:rand`."
  def around(chunk, spread \\ 0.125) do
    Map.new(chunk["parameters"] || %{}, fn {k, [low, high, usual]} ->
      {k, held(usual + :rand.normal() * spread * (high - low), low, high)}
    end)
  end

  @doc "The values with one parameter turned by a share of its range, -1 to 1, as far as the range goes. One that it does not have changes nothing."
  def turn(chunk, values, name, by) do
    case (chunk["parameters"] || %{})[name] do
      [low, high, usual] -> Map.put(values, name, held(Map.get(values, name, usual) + by * (high - low), low, high))
      nil -> values
    end
  end

  defp held(v, low, high), do: v |> max(low) |> min(high) |> Kernel.+(0.0)

  @doc "Those of some JSON files, each a list of them. Of two with one name the later one counts, and those that are `away` are left out. A file that is not there has none."
  def all(files) do
    chunks = Enum.flat_map(files, &read/1)
    last = chunks |> Enum.with_index() |> Map.new(fn {c, i} -> {c["name"], i} end)
    for {c, i} <- Enum.with_index(chunks), last[c["name"]] == i, c["away"] != true, do: c
  end

  @doc "Writes one into such a file, in the place of one with the same name."
  def keep(file, chunk) do
    File.mkdir_p!(Path.dirname(file))
    all = Enum.reject(read(file), &(&1["name"] == chunk["name"])) ++ [chunk]
    File.write!(file <> ".new", ["[\n", Enum.map_intersperse(all, ",\n", &JSON.encode!/1), "\n]\n"])
    File.rename!(file <> ".new", file)
  end

  defp read(file) do
    case File.read(file) do
      {:ok, text} -> JSON.decode!(text)
      {:error, :enoent} -> []
      {:error, why} -> raise File.Error, reason: why, action: "read", path: file
    end
  end
end
