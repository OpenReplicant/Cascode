defmodule Cascode.Regression do
  @moduledoc """
  Bayesian linear regression over named features, learned one example at a time: what each feature is worth, and how sure that is.

      r = Cascode.Regression.new(prior: 0.35, noise: 0.8)
      r = Cascode.Regression.learn(r, %{"always" => 1, "fast" => 1}, 1)       # it was liked
      r = Cascode.Regression.learn(r, %{"always" => 1, "slow" => 1}, -1)      # it was not
      fit = Cascode.Regression.fit(r)
      Cascode.Regression.predict(fit, %{"always" => 1, "fast" => 1})          # above 0
      Cascode.Regression.unsure(fit, %{"always" => 1, "loud" => 1})           # nothing is known of "loud"

  It serves for what people like, where a feature is a trait of what they got, and for what an action does (`Cascode.Dynamics`). It learns from tens of examples and says how far it can be trusted
  after them; it knows no more than sums, so what matters together has to be a feature of its own, and what is best in the middle needs its square beside it.

  **To choose with it**, ask `draw/2` for one set of weights out of all that fit what was seen, and take what is best by those. What might be good is then tried now and then, and less the more is known
  (Thompson sampling). `predict/2` on the fit itself takes what is best by what is known, and never finds out about the rest.

  **To compare two**, predict their difference: `%{"new" => 1, "old" => -1}`, with `unsure/2` for how far that may be off.

  Options of `new/1`: `:prior` (1.0), how far one feature may be expected to move the outcome before anything is known; `:noise` (1.0), how far an outcome is off for reasons that no feature tells; `:of`,
  the names of the outcomes when there are several, each example then giving a map of them. All values, with no process; to keep one, keep the examples and learn them again.
  """

  defmodule Fit do
    @moduledoc "What `Cascode.Regression.fit/1` gives: weights to predict with."
    @derive {Inspect, only: [:weights, :of]}
    defstruct names: [], root: {}, weights: %{}, of: nil, prior: 1.0, strange: nil
  end

  # by: the sums of products of two features, each pair once; to: those of a feature and an outcome
  defstruct by: %{}, to: %{}, of: nil, seen: 0, prior: 1.0, noise: 1.0

  @type features :: %{optional(term) => number}
  @type outcome :: number | %{optional(term) => number}

  def new(opts \\ []) do
    opts = Cascode.Options.validate!(opts, prior: 1.0, noise: 1.0, of: nil)
    struct!(__MODULE__, Map.new(opts))
  end

  @doc "An example: the features `x`, what came of it, and how much it counts. A feature that is not there is 0."
  def learn(r, x, y, weight \\ 1.0) do
    x = for {a, u} <- x, u != 0, do: {a, u}
    y = if r.of, do: for(o <- r.of, do: {o, Map.fetch!(y, o)}), else: [{nil, y}]

    by =
      for {a, u} <- x, reduce: r.by do
        by -> Map.put(by, a, for({b, v} <- x, b <= a, reduce: by[a] || %{}, do: (row -> add(row, b, weight * u * v))))
      end

    to =
      for {o, v} <- y, reduce: r.to do
        to -> Map.put(to, o, for({a, u} <- x, reduce: to[o] || %{}, do: (row -> add(row, a, weight * u * v))))
      end

    %{r | by: by, to: to, seen: r.seen + 1}
  end

  defp add(row, a, v), do: Map.update(row, a, v, &(&1 + v))

  @doc "What was learned until now, solved. It takes some hundredths of a second for a hundred features and grows with their third power, so ask once and predict often."
  def fit(r) do
    # P = S/noise² + 1/prior² and P w = b/noise², with P = L Lᵀ
    names = r.by |> Map.keys() |> Enum.sort()
    {n2, p2} = {r.noise * r.noise, r.prior * r.prior}

    root =
      names
      |> Enum.scan([], &[&1 | &2])
      |> Enum.map(fn [a | _] = until ->
        row = r.by[a]
        for b <- Enum.reverse(until), do: Map.get(row, b, 0.0) / n2 + if(a == b, do: 1 / p2, else: 0.0)
      end)
      |> cholesky()

    weights =
      Map.new(r.of || [nil], fn o ->
        b = for a <- names, do: (r.to[o] || %{}) |> Map.get(a, 0.0) |> Kernel./(n2)
        {o, names |> Enum.zip(back(root, forth(root, b))) |> Map.new()}
      end)

    %Fit{names: names, root: root, weights: weights, of: r.of, prior: r.prior}
  end

  @doc "What each feature is worth: `%{feature => number}`, or that for each outcome. Nothing is known of one that is not in it."
  def weights(%Fit{of: nil} = f), do: f.weights[nil]
  def weights(%Fit{} = f), do: f.weights

  @doc "What will come of the features `x`: a number, or one for each outcome."
  def predict(%Fit{of: nil} = f, x), do: sum(f, nil, x)
  def predict(%Fit{} = f, x), do: Map.new(f.of, &{&1, sum(f, &1, x)})

  defp sum(f, o, x) do
    weights = f.weights[o]
    Enum.reduce(x, 0.0, fn {a, v}, sum -> sum + v * Map.get_lazy(weights, a, fn -> strange(f.strange, {o, a}) end) end)
  end

  @doc "How far off `predict/2` may be, as a standard deviation, by what is not known about the features; the noise comes on top."
  def unsure(%Fit{} = f, x) do
    {known, strange} = Enum.split_with(x, fn {a, _} -> is_map_key(f.weights[hd(f.of || [nil])], a) end)
    known = Map.new(known)
    z = forth(f.root, for(a <- f.names, do: Map.get(known, a, 0) + 0.0))
    :math.sqrt(squares(z) + f.prior * f.prior * squares(for {_, v} <- strange, do: v))
  end

  defp squares(list), do: Enum.reduce(list, 0.0, &(&1 * &1 + &2))

  @doc """
  The fit with other weights: one draw out of all those that go with what was seen, for `predict/2`. `far`: how far from the likeliest it may be, 1.0 as far as it is unsure, 0.0 not at all. A feature
  that was never seen is worth something too, the same as long as this draw is asked. It uses `:rand` of the process that calls.
  """
  def draw(%Fit{} = f, far \\ 1.0) do
    weights =
      Map.new(f.weights, fn {o, w} ->
        off = back(f.root, for(_ <- f.names, do: :rand.normal()))
        {o, f.names |> Enum.zip_with(off, fn a, d -> {a, w[a] + far * d} end) |> Map.new()}
      end)

    %{f | weights: weights, strange: {far * f.prior, :rand.uniform(1_000_000)}}
  end

  # the same number for the same feature
  defp strange(nil, _), do: 0.0

  defp strange({far, seed}, name) do
    u = (:erlang.phash2({seed, name, 1}, 1_000_000) + 1) / 1_000_001
    v = :erlang.phash2({seed, name, 2}, 1_000_000) / 1_000_000
    far * :math.sqrt(-2 * :math.log(u)) * :math.cos(2 * :math.pi() * v)
  end

  ## Triangles: each row a tuple up to its own place

  defp cholesky(rows) do
    rows
    |> Enum.with_index()
    |> Enum.reduce({}, fn {row, i}, root -> Tuple.insert_at(root, i, List.to_tuple(row(row, root))) end)
  end

  # a row of the root: `own` is what it has so far, last first, and `j` the place it is at
  defp row(row, root), do: row(row, root, [], 0)
  # its own place is the last of a row
  defp row([v], _, own, _), do: Enum.reverse([:math.sqrt(v - squares(own)) | own])

  defp row([v | rest], root, own, j) do
    other = elem(root, j)
    row(rest, root, [(v - against(own, other, j - 1, 0.0)) / elem(other, j) | own], j + 1)
  end

  defp against([], _, _, sum), do: sum
  defp against([u | rest], row, i, sum), do: against(rest, row, i - 1, sum + u * elem(row, i))

  # L y = b
  defp forth(root, b) do
    {y, _} =
      Enum.reduce(b, {[], 0}, fn v, {y, i} ->
        row = elem(root, i)
        {[(v - against(y, row, i - 1, 0.0)) / elem(row, i) | y], i + 1}
      end)

    Enum.reverse(y)
  end

  # Lᵀ x = b: from the last one, each taken out of those before it
  defp back(root, b), do: back(root, Enum.reverse(b), tuple_size(root) - 1, [])
  defp back(_, [], _, x), do: x

  defp back(root, [v | rest], i, x) do
    row = elem(root, i)
    v = v / elem(row, i)
    {rest, _} = Enum.map_reduce(rest, i - 1, fn u, j -> {u - v * elem(row, j), j - 1} end)
    back(root, rest, i - 1, [v | x])
  end
end
