defmodule CascodeWeb.Cascade do
  @moduledoc """
  A design (`Cascode.Environment.Design`) as a map for `CascodeWeb.Map`: what is sensed, then each level in the order it is asked, with every rule and
  every step of a skill as a box, then what may be done. From a question, yes goes to the right and no goes down; what is
  left at the bottom of a level goes on to the next one. The id of a box is the JSON Pointer of its part.
  """
  alias Cascode.{FastPath, Patch}
  alias Cascode.Environment.Design
  alias CascodeWeb.Conditions

  @w 208
  @h 54
  # to the right there is room for a word on the line
  @right 62
  @down 22
  @pad 16
  @head 38
  @between 30

  @doc """
  The map. `:counts` says how many events went through each part, `:way` which parts are lit, and `:changed` is a function that says whether a
  part is another than in what runs.
  """
  def of(design, opts \\ []) do
    env = design["environment"]

    see = %{
      counts: opts[:counts] || %{},
      way: MapSet.new(opts[:way] || []),
      changed: opts[:changed] || fn _ -> false end
    }

    bands =
      [band("/environment/senses", "What it senses", row(env["senses"], "/environment/senses", &sense/1))] ++
        for({l, i} <- Enum.with_index(list(env["levels"])), do: level(l, "/environment/levels/#{i}", design)) ++
        [
          band(
            "/environment/actions",
            "What it may do",
            row(env["actions"] || %{"reply" => %{"do" => "reply"}}, "/environment/actions", &does/1)
          )
        ]

    width = bands |> Enum.map(& &1.w) |> Enum.max() |> max(3 * @w)

    {parts, links, y, _} =
      Enum.reduce(bands, {[], [], 0, nil}, fn b, {parts, links, y, above} ->
        whole = %{id: b.id, title: b.title, holds: true, at: [0, y, width, b.h]}
        moved = move(b, 0, y)

        down =
          if above,
            do: [%{from: above.id, to: b.id, loose: true, path: "M#{@pad + 24} #{above.end} L#{@pad + 24} #{y}"}],
            else: []

        {parts ++ [whole | moved.parts], links ++ down ++ moved.links, y + b.h + @between, %{id: b.id, end: y + b.h}}
      end)

    %{
      layout: "placed",
      width: width,
      height: y - @between,
      groups: [],
      parts: Enum.map(parts, &seen(&1, see)),
      links: Enum.map(links, &Map.put(&1, :lit, &1.from in see.way and &1.to in see.way))
    }
  end

  defp seen(p, see) do
    mark =
      cond do: (
             p.id in see.way and not Map.get(p, :holds, false) -> "on"
             not Map.get(p, :holds, false) and see.changed.(p.id) -> "warn"
             true -> nil
           )

    p |> Map.put(:mark, mark) |> Map.put(:count, see.counts[p.id])
  end

  ## The bands

  defp band(id, title, block) do
    inner = move(block, @pad, @head)

    %{
      id: id,
      title: title,
      parts: inner.parts,
      links: inner.links,
      w: block.w + 2 * @pad,
      h: @head + block.h + if(block.h == 0, do: 0, else: @pad)
    }
  end

  defp level(%{"level" => "rules"} = l, at, _),
    do: band(at, "rules: the first that holds answers", rules(l["rules"], at <> "/rules"))

  defp level(%{"level" => "cache"}, at, _), do: band(at, "cache: the very same event, as it was taught", nothing())

  defp level(%{"level" => "nearest"}, at, _),
    do: band(at, "nearest: the most alike of the cases it was taught", nothing())

  defp level(%{"level" => "decider", "decider" => name}, at, _),
    do: band(at, "decider: #{text(name)}, which the program gives", nothing())

  defp level(%{"level" => "skills"}, at, design) do
    blocks =
      for {name, s} <- all(design) do
        own = Patch.pointer(["skills", name])
        question = box(own <> "/triggers", name, about: applies(s["triggers"]), strong: true)
        %{ask: question, yes: [{"yes", decides(s["fast_path"], own <> "/fast_path")}]}
      end

    band(at, "skills: the one that applies decides, step by step", chain(blocks))
  end

  defp level(%{"level" => "model"} = l, at, _) do
    has =
      for {key, title} <- [{"files", "Files"}, {"memory", "Memory"}, {"skills", "What it can read up on"}],
          l[key],
          do: box("#{at}/#{key}", title, about: has(l[key]))

    named =
      for {key, about} <- [{"servers", "tools of a server"}, {"agents", "a helper"}],
          is_map(l[key]),
          {name, one} <- Enum.sort(l[key]) do
        box(at <> Patch.pointer([key, name]), name, about: text(is_map(one) && one["about"]) || about)
      end

    asked =
      box(at <> "/model", text(l["model"]) || text(l["class"]) || "model",
        about: "asked what no other knows",
        strong: true
      )

    band(at, "model: what nothing above knows", grid([asked | has ++ named]))
  end

  defp level(l, at, _), do: band(at, "not a level: #{inspect(l)}", nothing())

  # the ones that decide in their order, then those that are not finished
  defp all(design) do
    done = design |> well() |> Design.skills()
    done ++ Enum.reject(Enum.sort(design["skills"]), fn {name, _} -> List.keymember?(done, name, 0) end)
  end

  defp well(design),
    do: %{
      design
      | "skills" =>
          Map.filter(design["skills"], fn {_, s} -> is_map(s) and is_map(s["triggers"]) and whole?(s["triggers"]) end)
    }

  defp whole?(t), do: is_integer(t["priority"] || 0)

  defp row(all, at, about) when is_map(all) do
    grid(
      for {name, one} <- Enum.sort(all),
          do:
            box(at <> Patch.pointer([name]), name,
              about: if(is_map(one), do: about.(one), else: "not well formed"),
              strong: is_map(one) and one["ask"] == true
            )
    )
  end

  defp row(_, _, _), do: nothing()

  # three beside one another
  defp grid(boxes) do
    parts = for {b, i} <- Enum.with_index(boxes), do: %{b | at: [rem(i, 3) * (@w + 14), div(i, 3) * (@h + 12), @w, @h]}
    rows = ceil(length(boxes) / 3)
    %{parts: parts, links: [], w: min(length(boxes), 3) * (@w + 14) - 14, h: rows * (@h + 12) - 12, first: nil}
  end

  ## What decides

  defp rules(rules, at) when is_list(rules) do
    chain(
      for {r, i} <- Enum.with_index(rules) do
        own = "#{at}/#{i}"

        if fits?(fn -> FastPath.check_rule!(r) end),
          do: %{ask: box(own, Conditions.words(r["when"])), yes: [{"yes", answer(r, own <> "/action")}]},
          else: %{ask: box(own, "This rule is not well formed", loose: true), yes: []}
      end
    )
  end

  defp rules(_, _), do: nothing()

  defp decides(%{"rules" => rules}, at), do: rules(rules, at <> "/rules")

  defp decides(%{"tree" => node} = all, at) do
    if fits?(fn -> FastPath.check!(all) end),
      do: tree(node, at <> "/tree"),
      else: alone(box(at <> "/tree", "This tree is not well formed", loose: true))
  end

  defp decides(_, at), do: alone(box(at, "It has nothing to decide with yet", loose: true))

  defp tree(%{"if" => c} = n, at) do
    chain([
      %{
        ask: box(at, Conditions.words(c)),
        yes: [{"yes", tree(n["then"], at <> "/then")}],
        no: tree(n["else"], at <> "/else")
      }
    ])
  end

  defp tree(%{"ask" => name} = n, at) do
    arms = for {value, node} <- Enum.sort(n["then"]), do: {value, tree(node, at <> Patch.pointer(["then", value]))}

    chain([
      %{
        ask: box(at, name, about: "a decision", strong: true),
        yes: arms,
        no: tree(n["else"], at <> "/else")
      }
    ])
  end

  defp tree(%{"abstain" => true}, at), do: alone(box(at, "Goes on to the next level", loose: true))
  defp tree(n, at), do: answer(n, at)

  defp answer(n, at),
    do: alone(box(at, n["action"], about: "#{round(Map.get(n, "confidence", 1.0) * 100)}% sure", strong: true))

  defp fits?(check) do
    check.()
    true
  rescue
    _ -> false
  end

  # questions one under another: the answers of each to its right, and what follows a no below it
  defp chain(steps) do
    {block, _} =
      Enum.reduce(steps, {nothing(), nil}, fn step, {all, before} ->
        y = if all.h == 0, do: 0, else: all.h + @down
        ask = %{step.ask | at: [0, y, @w, @h]}
        down = if before, do: [below(before, ask, "no")], else: []

        {right, h} =
          Enum.map_reduce(step.yes, y, fn {said, block}, at ->
            placed = move(block, @w + @right, at)
            {{said, placed}, at + max(block.h, @h) + 12}
          end)

        high = if right == [], do: y + @h, else: max(h - 12, y + @h)

        all = %{
          parts: all.parts ++ [ask] ++ Enum.flat_map(right, fn {_, b} -> b.parts end),
          links: all.links ++ down ++ Enum.flat_map(right, fn {said, b} -> beside(ask, b, said) ++ b.links end),
          w: Enum.max([all.w, @w | Enum.map(right, fn {_, b} -> @w + @right + b.w end)]),
          h: high,
          first: all.first || ask
        }

        case step[:no] do
          nil ->
            {all, ask}

          block ->
            under = move(block, 0, high + @down)

            {%{
               all
               | parts: all.parts ++ under.parts,
                 links: all.links ++ [below(ask, under.first, "no")] ++ under.links,
                 w: max(all.w, under.w),
                 h: high + @down + block.h
             }, nil}
        end
      end)

    block
  end

  defp beside(ask, %{first: %{} = first}, said) do
    [x, y, w, h] = ask.at
    [x2, y2, _, h2] = first.at
    {a, b} = {y + div(h, 2), y2 + div(h2, 2)}
    middle = x + w + div(@right, 2) - 8

    path =
      if a == b, do: "M#{x + w} #{a} L#{x2} #{b}", else: "M#{x + w} #{a} L#{middle} #{a} L#{middle} #{b} L#{x2} #{b}"

    [%{from: ask.id, to: first.id, path: path, text: said, text_at: [x2 - 24, b - 9]}]
  end

  defp beside(_, _, _), do: []

  defp below(a, b, said) do
    [x, y, _, h] = a.at
    [_, y2, _, _] = b.at
    %{from: a.id, to: b.id, path: "M#{x + 24} #{y + h} L#{x + 24} #{y2}", text: said, text_at: [x + 40, y2 - 11]}
  end

  defp nothing, do: %{parts: [], links: [], w: 0, h: 0, first: nil}
  defp alone(box), do: %{parts: [box], links: [], w: @w, h: @h, first: box}

  defp box(id, title, more \\ []), do: Map.merge(%{id: id, title: to_string(title), at: [0, 0, @w, @h]}, Map.new(more))

  defp move(block, x, y) do
    shift = fn [a, b, w, h] -> [a + x, b + y, w, h] end

    %{
      block
      | parts: Enum.map(block.parts, &%{&1 | at: shift.(&1.at)}),
        links:
          Enum.map(block.links, fn l ->
            [tx, ty] = l.text_at
            %{l | path: shift_path(l.path, x, y), text_at: [tx + x, ty + y]}
          end)
    }
    |> then(&if(block[:first], do: %{&1 | first: %{block.first | at: shift.(block.first.at)}}, else: &1))
  end

  defp shift_path(path, x, y) do
    Regex.replace(~r/([ML])(-?\d+) (-?\d+)/, path, fn _, step, a, b ->
      "#{step}#{String.to_integer(a) + x} #{String.to_integer(b) + y}"
    end)
  end

  ## In a few words

  @doc "When a skill applies."
  def applies(%{"on" => %{"field" => field, "in" => values}} = t) when is_list(values) do
    "#{field} is #{Enum.map_join(values, " or ", &Conditions.shown/1)}" <>
      if(t["when"] || t["unless"], do: ", with conditions", else: "")
  end

  def applies(_), do: "not said when"

  @doc "Where a source has its events from."
  def sense(%{"from" => "person"}), do: "a person's messages"
  def sense(%{"from" => "post"}), do: "sent by a program"
  def sense(%{"from" => "actions"}), do: "what it did itself"
  def sense(%{"from" => "timer", "at" => at}), do: "at #{text(at)}"
  def sense(%{"from" => "timer", "every_ms" => ms}) when is_integer(ms), do: "every #{div(ms, 1000)} s"
  def sense(%{"from" => "file", "path" => path}) when is_binary(path), do: Path.basename(path)
  def sense(%{"url" => url}) when is_binary(url), do: String.replace(url, ~r{\Ahttps?://}, "")
  def sense(s), do: text(s["from"]) || "not said from where"

  @doc "What an action does."
  def does(a), do: if(a["ask"] == true, do: "after your yes: ", else: "") <> done(a)

  defp done(%{"do" => "http", "url" => url}) when is_binary(url), do: String.replace(url, ~r{\Ahttps?://}, "")
  defp done(%{"do" => "tool"} = a), do: "tool #{text(a["tool"])}"
  defp done(%{"do" => "reply"}), do: "the answer goes back"
  defp done(%{"do" => "nothing"}), do: "nothing is done"
  defp done(_), do: "not said what"

  defp has(%{"path" => path}) when is_binary(path), do: Path.basename(path)
  defp has(%{"board" => board}), do: "board #{text(board)}"
  defp has(other), do: text(other)

  defp text(t), do: if(is_binary(t), do: t)
  defp list(l), do: if(is_list(l), do: Enum.filter(l, &is_map/1), else: [])
end
