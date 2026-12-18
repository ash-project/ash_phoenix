# SPDX-FileCopyrightText: 2020 ash_phoenix contributors <https://github.com/ash-project/ash_phoenix/graphs/contributors>
#
# SPDX-License-Identifier: MIT

alias AshPhoenix.Test.NestedFormMatching, as: ThisTest

defmodule ThisTest.Order do
  use Ash.Resource,
    data_layer: Ash.DataLayer.Ets,
    domain: AshPhoenix.Test.DummyDomain

  attributes do
    uuid_primary_key :id
  end

  relationships do
    has_many :lines, ThisTest.OrderLine, public?: true
  end

  actions do
    defaults [:read, :create]

    update :update do
      require_atomic? false
      argument :lines, {:array, :map}
      change manage_relationship(:lines, type: :direct_control)
    end
  end
end

defmodule ThisTest.OrderLine do
  use Ash.Resource,
    data_layer: Ash.DataLayer.Ets,
    domain: AshPhoenix.Test.DummyDomain

  # the primary key is `code` + `batch`, a row posting only `code` posts part of it
  attributes do
    attribute :code, :string, primary_key?: true, allow_nil?: false, public?: true
    attribute :batch, :string, primary_key?: true, allow_nil?: false, public?: true
    attribute :note, :string, public?: true
  end

  relationships do
    belongs_to :order, ThisTest.Order

    has_many :parts, ThisTest.Part,
      source_attribute: :code,
      destination_attribute: :line_code,
      public?: true
  end

  actions do
    defaults [:read, :destroy, create: [:code, :batch, :note]]

    update :update do
      primary? true
      require_atomic? false
      accept [:code, :batch, :note]
      argument :parts, {:array, :map}
      change manage_relationship(:parts, type: :direct_control)
    end
  end
end

defmodule ThisTest.Part do
  use Ash.Resource,
    data_layer: Ash.DataLayer.Ets,
    domain: AshPhoenix.Test.DummyDomain

  attributes do
    attribute :code, :string, primary_key?: true, allow_nil?: false, public?: true
    attribute :batch, :string, primary_key?: true, allow_nil?: false, public?: true
    attribute :note, :string, public?: true
    attribute :line_code, :string, public?: true
  end

  actions do
    defaults [:read, :destroy, create: [:code, :batch, :note], update: [:code, :batch, :note]]
  end
end

defmodule ThisTest do
  @moduledoc """
  Properties of how `AshPhoenix.Form.validate/3` matches posted rows of a list of
  nested forms to the stored rows the form was built with.

  A stored row is a `{code, batch}` primary key. A posted row is one of:

    * `:none` - posts no primary key field
    * `{:partial, code}` - posts only `code`
    * `{:whole, code, batch}` - posts the whole primary key
    * `{:create, row}` - any of the above, posted as a create form
    * `{:with_parts, row, part_rows}` - any of the above, with rows nested in it

  The result of a validation is, per posted row, the position the matched stored
  row had when the form was built, or `nil` for a row that got a new form.
  """
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias AshPhoenix.Form

  @runs 500

  property "a stored row is never matched by two rows that post part of their key or none of it" do
    check all(
            stored <- stored_rows(),
            posted <- posted_rows(one_of([keyless_row(), partial_row()])),
            max_runs: @runs
          ) do
      matched = stored |> validate(posted) |> matched_positions() |> Enum.reject(&is_nil/1)

      assert matched == Enum.uniq(matched), explain(stored: stored, posted: posted)
    end
  end

  property "whole-key rows match by key, keyless rows match by position" do
    check all(
            stored <- stored_rows(),
            posted <- posted_rows(one_of([keyless_row(), whole_row()])),
            max_runs: @runs
          ) do
      expected =
        posted
        |> Enum.with_index()
        |> Enum.map(fn
          {:none, index} -> if index < length(stored), do: index
          {{:whole, code, batch}, _index} -> Enum.find_index(stored, &(&1 == {code, batch}))
        end)

      assert stored |> validate(posted) |> matched_positions() == expected,
             explain(stored: stored, posted: posted)
    end
  end

  property "a row posting the key of the stored row at its own position keeps that row" do
    check all(
            stored <- stored_rows(),
            posted <- posted_rows(),
            position <- integer(0..(min(length(stored), length(posted)) - 1)),
            key <- key_kind(),
            max_runs: @runs
          ) do
      [row] = rows_of(stored, [position], key)
      posted = List.replace_at(posted, position, row)

      assert stored |> validate(posted) |> matched_positions() |> Enum.at(position) == position,
             explain(stored: stored, posted: posted)
    end
  end

  property "validating the same rows again matches the same stored rows" do
    check all(stored <- stored_rows(), posted <- posted_rows(), max_runs: @runs) do
      once = validate(stored, posted)
      twice = Form.validate(once, params(posted))

      assert matched_positions(twice) == matched_positions(once),
             explain(stored: stored, posted: posted)
    end
  end

  property "rows each posting part of the key of a different stored row follow those rows" do
    check all(
            stored <- stored_rows_with_distinct_codes(),
            order <- reordering(stored),
            count <- integer(1..length(stored)),
            max_runs: @runs
          ) do
      # any number of the stored rows, in any order
      positions = Enum.take(order, count)
      posted = rows_of(stored, positions, :partial)

      assert stored |> validate(posted) |> matched_positions() == positions,
             explain(stored: stored, posted: posted)
    end
  end

  property "the second of two reorderings in a row is the one followed" do
    check all(
            stored <- stored_rows_with_distinct_codes(),
            first <- reordering(stored),
            second <- reordering(stored),
            first_key <- key_kind(),
            second_key <- key_kind(),
            max_runs: @runs
          ) do
      form =
        stored
        |> validate(rows_of(stored, first, first_key))
        |> Form.validate(params(rows_of(stored, second, second_key)))

      assert matched_positions(form) == second,
             explain(stored: stored, first: first, second: second)
    end
  end

  property "rows nested in a reordered row follow their stored rows too" do
    check all(
            stored <- stored_rows_with_distinct_codes(),
            order <- reordering(stored),
            parts <- list_of(stored_rows_with_distinct_codes(), length: length(stored)),
            part_orders <- fixed_list(Enum.map(parts, &reordering/1)),
            key <- key_kind(),
            max_runs: @runs
          ) do
      posted =
        for {row, position} <- Enum.zip(rows_of(stored, order, key), order) do
          part_rows = rows_of(Enum.at(parts, position), Enum.at(part_orders, position), :partial)
          {:with_parts, row, part_rows}
        end

      form = stored |> form(parts) |> Form.validate(params(posted))
      explanation = explain(stored: stored, parts: parts, posted: posted)

      assert matched_positions(form) == order, explanation

      for {line_form, position} <- Enum.zip(form.forms[:lines], order) do
        assert matched_positions(line_form, :parts) == Enum.at(part_orders, position), explanation
      end
    end
  end

  property "rows posting a key and left by the drop param keep their stored rows" do
    check all(
            stored <- stored_rows_with_distinct_codes(),
            drop? <- list_of(boolean(), length: length(stored)),
            key <- key_kind(),
            max_runs: @runs
          ) do
      dropped = Enum.filter(positions(stored), &Enum.at(drop?, &1))

      params =
        stored
        |> rows_of(positions(stored), key)
        |> params()
        |> Map.put("_drop_lines", Enum.map(dropped, &to_string/1))

      assert stored |> form() |> Form.validate(params) |> matched_positions() ==
               positions(stored) -- dropped,
             explain(stored: stored, dropped: dropped)
    end
  end

  property "a row posted as a create form never matches a stored row" do
    check all(
            stored <- stored_rows(),
            posted <- posted_rows(),
            index <- integer(0..(length(posted) - 1)),
            max_runs: @runs
          ) do
      posted = List.update_at(posted, index, &{:create, &1})

      form =
        stored |> validate(posted) |> Map.fetch!(:forms) |> Map.fetch!(:lines) |> Enum.at(index)

      assert {form.type, form.data} == {:create, nil}, explain(stored: stored, posted: posted)
    end
  end

  property "each form has the values of the row posted at its position" do
    check all(stored <- stored_rows(), posted <- posted_rows(), max_runs: @runs) do
      forms = validate(stored, posted).forms[:lines]

      for {form, index} <- Enum.with_index(forms),
          {field, value} <- rows_params(posted)[to_string(index)] do
        assert Form.value(form, String.to_existing_atom(field)) == value,
               explain(stored: stored, posted: posted)
      end
    end
  end

  property "there is one form per posted row, named and numbered by its position" do
    check all(stored <- stored_rows(), posted <- posted_rows(), max_runs: @runs) do
      forms = validate(stored, posted).forms[:lines]

      assert Enum.map(forms, &{&1.id, &1.name}) ==
               Enum.map(positions(posted), &{"form_lines_#{&1}", "form[lines][#{&1}]"}),
             explain(stored: stored, posted: posted)
    end
  end

  # generators

  defp stored_rows do
    {member_of(~w(a b c)), member_of(~w(x y))}
    |> list_of(min_length: 1, max_length: 4)
    |> map(&Enum.uniq/1)
  end

  defp stored_rows_with_distinct_codes do
    map(stored_rows(), fn stored -> Enum.uniq_by(stored, &elem(&1, 0)) end)
  end

  # the positions of the stored rows, in any order
  defp reordering(stored) do
    integer()
    |> list_of(length: length(stored))
    |> map(fn shuffle -> Enum.sort_by(positions(stored), &Enum.at(shuffle, &1)) end)
  end

  defp posted_rows(row \\ posted_row()), do: list_of(row, min_length: 1, max_length: 4)

  defp posted_row, do: one_of([keyless_row(), partial_row(), whole_row()])
  defp keyless_row, do: constant(:none)
  defp partial_row, do: map(member_of(~w(a b c z)), &{:partial, &1})

  defp whole_row do
    map({member_of(~w(a b c z)), member_of(~w(x y))}, fn {code, batch} ->
      {:whole, code, batch}
    end)
  end

  defp key_kind, do: member_of([:partial, :whole])

  # helpers

  defp positions(rows), do: Enum.to_list(0..(length(rows) - 1))

  # rows posting the keys of the stored rows at the given positions
  defp rows_of(stored, positions, key_kind) do
    Enum.map(positions, fn position ->
      case {Enum.at(stored, position), key_kind} do
        {{code, _batch}, :partial} -> {:partial, code}
        {{code, batch}, :whole} -> {:whole, code, batch}
      end
    end)
  end

  defp validate(stored, posted) do
    stored |> form() |> Form.validate(params(posted))
  end

  # `parts` are the stored rows nested in each stored row
  defp form(stored, parts \\ []) do
    lines =
      for {{code, batch}, position} <- Enum.with_index(stored) do
        parts =
          for {{code, batch}, position} <- Enum.with_index(Enum.at(parts, position, [])) do
            %ThisTest.Part{code: code, batch: batch, note: to_string(position)}
          end

        %ThisTest.OrderLine{code: code, batch: batch, note: to_string(position), parts: parts}
      end

    %ThisTest.Order{id: Ash.UUID.generate(), lines: lines}
    |> Form.for_update(:update, forms: [auto?: true])
  end

  defp params(posted), do: %{"lines" => rows_params(posted)}

  defp rows_params(posted) do
    posted
    |> Enum.with_index()
    |> Map.new(fn {row, index} ->
      {to_string(index), Map.put(row_params(row), "note", "posted #{index}")}
    end)
  end

  defp row_params(:none), do: %{}
  defp row_params({:partial, code}), do: %{"code" => code}
  defp row_params({:whole, code, batch}), do: %{"code" => code, "batch" => batch}
  defp row_params({:create, row}), do: Map.put(row_params(row), "_form_type", "create")

  defp row_params({:with_parts, row, part_rows}) do
    Map.put(row_params(row), "parts", rows_params(part_rows))
  end

  # the stored row's position was written to its `note` when the form was built
  defp matched_positions(form, key \\ :lines) do
    Enum.map(form.forms[key], &(&1.data && String.to_integer(&1.data.note)))
  end

  defp explain(values) do
    Enum.map_join(values, "\n", fn {name, value} -> "#{name}: #{inspect(value)}" end)
  end
end
