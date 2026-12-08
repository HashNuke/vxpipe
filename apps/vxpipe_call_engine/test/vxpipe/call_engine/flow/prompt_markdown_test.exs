defmodule Vxpipe.CallEngine.Flow.PromptMarkdownTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.Flow.PromptMarkdown

  @fixture_path Path.expand("../../../../priv/prompt_markdown_cases.json", __DIR__)

  defp cases do
    @fixture_path |> File.read!() |> JSON.decode!() |> Map.fetch!("cases")
  end

  test "shared fixture literal ranges match across languages" do
    for %{"name" => name, "prompt" => prompt, "literals" => literals} <- cases() do
      expected = Enum.map(literals, fn [s, e] -> {s, e} end)

      assert PromptMarkdown.literal_ranges(prompt) == expected,
             "literals mismatch for case #{name}"
    end
  end

  test "shared fixture suppression probes match across languages" do
    for %{"name" => name, "prompt" => prompt, "probes" => probes} <- cases() do
      for %{"start" => s, "end" => e, "suppressed" => expected} <- probes do
        assert PromptMarkdown.suppressed?(prompt, s, e) == expected,
               "suppression mismatch for case #{name} [#{s},#{e})"
      end
    end
  end

  test "byte offsets stay exact with emoji before literals" do
    # "🙂 " is 5 bytes (4 + space), "`code`" is 6 bytes
    prompt = "🙂 `code` 🙂"
    assert PromptMarkdown.literal_ranges(prompt) == [{5, 11}]
    assert PromptMarkdown.suppressed?(prompt, 6, 10) == true
    assert PromptMarkdown.suppressed?(prompt, 0, 4) == false
  end

  test "invalid ranges are never suppressed" do
    prompt = "Use `code` here."
    assert PromptMarkdown.suppressed?(prompt, 5, 5) == false
    assert PromptMarkdown.suppressed?(prompt, 9, 5) == false
    assert PromptMarkdown.suppressed?(prompt, -1, 5) == false
    assert PromptMarkdown.suppressed?(prompt, 0, byte_size(prompt) + 10) == false
  end

  test "scanning is bounded to 32 KiB" do
    # Fence placed entirely after the 32 KiB prefix must be ignored.
    prefix = String.duplicate("a", 32_768)
    after_fence = "\n```\ncode\n```\n"
    prompt = prefix <> after_fence
    assert PromptMarkdown.literal_ranges(prompt) == []

    # Fence inside the prefix is still detected.
    inner = "```\ncode\n```\n" <> String.duplicate("b", 32_768)
    ranges = PromptMarkdown.literal_ranges(inner)
    assert ranges == [{0, 12}]
  end

  @tag timeout: 2_000
  test "long indentation is scanned within the editor budget" do
    assert [] == PromptMarkdown.literal_ranges(String.duplicate(" ", 32_768))
  end

  test "32 KiB of short code spans scans without per-character range rescans" do
    prompt = String.duplicate("`a` ", div(32_768, 4))
    assert byte_size(prompt) == 32_768

    ranges = PromptMarkdown.literal_ranges(prompt)
    assert length(ranges) == 8_192
    assert hd(ranges) == {0, 3}
    assert PromptMarkdown.suppressed?(prompt, 1, 2) == true
    assert PromptMarkdown.suppressed?(prompt, 3, 4) == false
  end

  test "parse-once document agrees with per-call suppression" do
    for %{"prompt" => prompt, "probes" => probes} <- cases() do
      doc = PromptMarkdown.parse(prompt)
      assert doc.ranges == PromptMarkdown.literal_ranges(prompt)
      assert doc.source == prompt or byte_size(prompt) > 32_768

      for %{"start" => s, "end" => e, "suppressed" => expected} <- probes do
        assert PromptMarkdown.suppressed_in_doc?(doc, prompt, s, e) == expected
        assert PromptMarkdown.suppressed_with_ranges?(prompt, s, e, doc.ranges) == expected
      end
    end
  end
end
