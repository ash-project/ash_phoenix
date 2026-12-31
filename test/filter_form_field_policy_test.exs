# SPDX-FileCopyrightText: 2020 ash_phoenix contributors <https://github.com/ash-project/ash_phoenix/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule AshPhoenix.FilterFormFieldPolicyTest do
  use ExUnit.Case, async: false

  alias AshPhoenix.FilterForm

  defmodule Employee do
    use Ash.Resource,
      domain: AshPhoenix.FilterFormFieldPolicyTest.Domain,
      data_layer: Ash.DataLayer.Ets,
      authorizers: [Ash.Policy.Authorizer]

    ets do
      private? true
    end

    actions do
      defaults [:read, :destroy, create: [:name, :salary, :manager_id]]
    end

    attributes do
      uuid_primary_key :id
      attribute :name, :string, public?: true
      attribute :salary, :integer, public?: true
    end

    relationships do
      belongs_to :manager, __MODULE__, public?: true
      has_many :reports, __MODULE__, destination_attribute: :manager_id, public?: true
    end

    aggregates do
      sum :reports_salary, :reports, :salary, public?: true
    end

    policies do
      policy always() do
        authorize_if always()
      end
    end

    field_policies do
      field_policy [:salary, :reports_salary] do
        authorize_if actor_attribute_equals(:admin, true)
      end

      field_policy :* do
        authorize_if always()
      end
    end
  end

  defmodule Domain do
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource AshPhoenix.FilterFormFieldPolicyTest.Employee
    end
  end

  @staff %{id: "staff", admin: false}
  @admin %{id: "admin", admin: true}

  setup do
    alice = Ash.create!(Employee, %{name: "alice", salary: 250_000}, authorize?: false)
    Ash.create!(Employee, %{name: "bob", salary: 60_000, manager_id: alice.id}, authorize?: false)
    :ok
  end

  defp names(params, actor) do
    form = FilterForm.new(Employee, params: params)

    Employee
    |> FilterForm.filter!(form)
    |> Ash.read!(actor: actor)
    |> Enum.map(& &1.name)
    |> Enum.sort()
  end

  test "a filter on an attribute the actor cannot see does not reveal its value" do
    params = %{field: "salary", operator: "greater_than", value: "200000"}

    assert names(params, @staff) == []
    assert names(params, @admin) == ["alice"]
  end

  test "a filter on an attribute of a related resource the actor cannot see does not reveal its value" do
    params = %{field: "salary", path: "manager", operator: "greater_than", value: "200000"}

    assert names(params, @staff) == []
    assert names(params, @admin) == ["bob"]
  end

  test "a stored filter map applied as input does not reveal the value" do
    form =
      FilterForm.new(Employee,
        params: %{field: "salary", operator: "greater_than", value: "200000"}
      )

    {:ok, filter} = FilterForm.to_filter_map(form)

    read = fn actor ->
      Employee
      |> Ash.Query.filter_input(filter)
      |> Ash.read!(actor: actor)
      |> Enum.map(& &1.name)
    end

    assert read.(@staff) == []
    assert read.(@admin) == ["alice"]
  end

  test "a filter on an aggregate the actor cannot see does not reveal its value" do
    params = %{field: "reports_salary", operator: "greater_than", value: "50000"}

    assert names(params, @staff) == []
    assert names(params, @admin) == ["alice"]
  end
end
