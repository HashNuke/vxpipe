defmodule Vxpipe.CallEngine.Flow.BriefingTemplateTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.FlowDefinition
  alias Vxpipe.CallEngine.Flow.BriefingTemplate

  defp flow(notice, owner \\ "staff") do
    source = %{
      schema_version: FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "agent"},
      defaults: %{model_type: "llm", capabilities: %{}},
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "staff" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "transfer"}
        },
        "agent" => %{type: "agent", prompt: String.duplicate("instructions ", 10)}
      },
      call_variables: %{
        sections: %{
          "request" => %{
            schema: %{
              "type" => "object",
              "properties" => %{
                "name" => %{"type" => "string"},
                "ready" => %{"type" => "boolean"},
                "people" => %{
                  "type" => "array",
                  "items" => %{
                    "type" => "object",
                    "properties" => %{"name" => %{"type" => "string"}}
                  }
                }
              }
            }
          }
        }
      }
    }

    FlowDefinition.new(put_in(source, [:participants, owner, :transfer_notice], notice),
      resource_id: "support",
      revision: 1
    )
  end

  test "a hidden starting caller notice never becomes a runtime briefing" do
    assert {:ok, flow} = flow("{{ unclosed", "caller")
    assert flow.participants["caller"].transfer_notice == nil
    assert flow.participants["caller"].briefing_template == nil
  end

  for invalid <- [
        "{{ request.name",
        "{{ request.missing }}",
        "{{ unknown.name }}",
        "{% if unknown.name %}yes{% endif %}",
        "{{ request.name | default: request.old }}",
        "{{ request.name | unknown_filter }}",
        "{% for item in request.people %}{{ missing.name }}{% endfor %}",
        "{% for item in request.people %}ok{% endfor %}{{ item.name }}",
        "{% assign copy = copy %}{{ copy }}",
        "{% assign copy = request.people %}{{ copy[missing.index] }}",
        "{% if typo %}{% assign typo = 1 %}{% endif %}"
      ] do
    @invalid invalid
    test "rejects invalid briefing #{invalid}" do
      assert {:error, error} = flow(@invalid)
      assert error.details["path"] == ["participants", "staff", "transfer_notice"]
    end
  end

  test "rejects a render tag with a filesystem-specific diagnostic" do
    assert {:error, error} = flow("{% if request.ready %}{% render 'private' %}{% endif %}")
    assert error.details["reason"] == "must not render other templates"
  end

  defp render(notice, values) do
    assert {:ok, flow} = flow(notice)
    BriefingTemplate.render(flow.participants["staff"].briefing_template, values)
  end

  test "loops over declared arrays with local access and captures an assigned value" do
    template =
      "{% assign list = request.people %}{% capture text %}{% for p in list %}{{ forloop.index }}.{{ p.name }} {% endfor %}{% endcapture %}{{ text | strip }}"

    assert {:ok, "1.Ada 2.Ben"} =
             render(template, %{
               "request" => %{"people" => [%{"name" => "Ada"}, %{"name" => "Ben"}]}
             })
  end

  test "allows ranges, counters, loop control and other standard tags" do
    template =
      "{% doc %}{% render 'example' %}{% enddoc %}{% for n in (1..4) %}{% if n == 1 %}{% continue %}{% endif %}{% ifchanged %}{% cycle 'A','B' %}{% endifchanged %}{% if n == 3 %}{% break %}{% endif %}{% endfor %}{% increment count %}{{ count }}{% decrement count %}"

    assert {:ok, "AB010"} = render(template, %{})

    assert {:ok, table} =
             render(
               "{% tablerow n in (1..2) %}{{ tablerowloop.col }}={{ n }}{% endtablerow %}",
               %{}
             )

    assert table =~ "1=1"
    assert table =~ "2=2"
  end

  test "supports offset continue and conditional assignments used after the branch" do
    template =
      "{% for n in (1..3) limit:1 %}{{ n }}{% endfor %}{% for n in (1..3) offset:continue %}{{ n }}{% endfor %}{% if request.ready %}{% assign sign = '!' %}{% endif %}{{ sign }}"

    assert {:ok, "123!"} = render(template, %{"request" => %{"ready" => true}})
  end

  test "checks declared array paths through indexed, first and last Liquid accesses" do
    values = %{"request" => %{"people" => [%{"name" => "Ada"}]}}

    template =
      "{% assign i = 0 %}{{ request.people[i].name }} {{ request.people.first.name }} {{ request.people.last.name }} {{ request.people.size }}"

    assert {:ok, "Ada Ada Ada 1"} = render(template, values)
    assert {:error, _} = flow("{{ request.people[0].typo }}")
    assert {:error, _} = flow("{{ request.people[missing].name }}")
  end

  test "standard default handles both unset and false values" do
    for variables <- [%{}, %{"request" => %{"ready" => false}}] do
      assert {:ok, "pending"} = render("{{ request.ready | default: 'pending' }}", variables)
    end
  end

  test "a collected Liquid error fails the briefing" do
    assert {:error, :render_failed} = render("{{ request.name | upcase: 1 }}", %{})
  end

  test "applies the byte limit to final output after standard filters" do
    assert {:ok, flow} = flow("{{ request.name | base64_encode | truncate: 10 }}")
    template = flow.participants["staff"].briefing_template

    assert {:ok, "eHh4eHh..."} =
             BriefingTemplate.render(template, %{
               "request" => %{"name" => String.duplicate("x", 4000)}
             })
  end

  test "renders only supplied section values, with empty text for unset variables and a byte limit" do
    assert {:ok, flow} = flow("For {{ request.name | upcase }}.")
    template = flow.participants["staff"].briefing_template

    assert {:ok, "For ADA."} =
             BriefingTemplate.render(template, %{"request" => %{"name" => "Ada"}})

    assert {:ok, "For ."} = BriefingTemplate.render(template, %{})

    assert {:error, :output_too_large} =
             BriefingTemplate.render(template, %{
               "request" => %{"name" => String.duplicate("a", 4096)}
             })
  end
end
