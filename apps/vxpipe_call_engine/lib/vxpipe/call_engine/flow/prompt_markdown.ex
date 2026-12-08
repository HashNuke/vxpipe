defmodule Vxpipe.CallEngine.Flow.PromptMarkdown do
  @moduledoc """
  Markdown literal byte-range reader for flow prompt mentions.

  Returns half-open UTF-8 byte ranges where mention syntax stays literal:
  fenced code blocks, inline code spans, inline link destinations, inline
  autolinks (`<https://...>`) and reference-definition URLs
  (`[label]: https://...`). `suppressed?/3` reports whether a candidate
  `[start, end)` byte range must not bind, covering escaped triggers, email
  context and any partial overlap with a literal range. Scanning is linear
  and bounded to 32 KiB.

  Inline code spans close at the first same-length backtick run; a backslash
  before the closing run is literal content, not an escape. Spans may cross
  single newlines but never blank lines.

  For prompts with many mentions, parse once with `parse/1` and reuse the
  result with `suppressed_in_doc?/4` or `suppressed_with_ranges?/4` instead of
  calling `suppressed?/3` (which scans per call).
  """

  alias Vxpipe.CallEngine.Flow.PromptMarkdown.Links

  @max_prompt_bytes 32_768

  @type range :: {non_neg_integer(), non_neg_integer()}

  @type doc :: %{
          source: binary(),
          ranges: [range()],
          tuple: tuple(),
          count: non_neg_integer()
        }

  @doc """
  Parses the prompt once, returning the truncated source plus sorted disjoint
  literal ranges. Reuse the result for many suppression checks.
  """
  @spec parse(String.t()) :: doc()
  def parse(prompt) when is_binary(prompt) do
    source = truncate(prompt)
    fenced = fenced_ranges(source)
    fenced_tuple = List.to_tuple(fenced)
    fenced_count = tuple_size(fenced_tuple)
    inline = inline_code_ranges(source, fenced_tuple, fenced_count)
    blocked = merge_sorted(fenced, inline)
    blocked_tuple = List.to_tuple(blocked)
    blocked_count = tuple_size(blocked_tuple)
    links = Links.link_url_ranges(source, blocked_tuple, blocked_count)
    autos = Links.autolink_ranges(source, blocked_tuple, blocked_count)
    refdefs = Links.refdef_ranges(source, blocked_tuple, blocked_count)
    ranges = merge_sorted(merge_sorted(blocked, links), merge_sorted(autos, refdefs))
    %{source: source, ranges: ranges, tuple: List.to_tuple(ranges), count: length(ranges)}
  end

  @spec literal_ranges(String.t()) :: [range()]
  def literal_ranges(prompt) when is_binary(prompt) do
    parse(prompt).ranges
  end

  @spec suppressed?(String.t(), integer(), integer()) :: boolean()
  def suppressed?(prompt, start, finish)
      when is_binary(prompt) and is_integer(start) and is_integer(finish) do
    doc = parse(prompt)
    suppressed_in_doc?(doc, prompt, start, finish)
  end

  def suppressed?(_prompt, _start, _finish), do: false

  @doc """
  Suppression check against a `parse/1` document. `prompt` is the original
  prompt (for escape/email/boundary checks); the document holds the truncated
  source and precomputed ranges.
  """
  @spec suppressed_in_doc?(doc(), String.t(), integer(), integer()) :: boolean()
  def suppressed_in_doc?(%{tuple: tuple, count: count}, prompt, start, finish)
      when is_binary(prompt) and is_integer(start) and is_integer(finish) do
    size = byte_size(prompt)

    cond do
      start < 0 -> false
      finish <= start -> false
      finish > size -> false
      not boundary?(prompt, start) -> false
      not boundary?(prompt, finish) -> false
      escaped?(prompt, start) and mention_trigger?(prompt, start, size) -> true
      email_context?(prompt, start) -> true
      true -> overlaps_sorted?(tuple, count, start, finish)
    end
  end

  def suppressed_in_doc?(_doc, _prompt, _start, _finish), do: false

  @doc """
  Suppression check against precomputed `literal_ranges/1` output, without
  rescanning the prompt for ranges. Escape/email/boundary checks still read
  `prompt` directly.
  """
  @spec suppressed_with_ranges?(String.t(), integer(), integer(), [range()]) :: boolean()
  def suppressed_with_ranges?(prompt, start, finish, ranges)
      when is_binary(prompt) and is_integer(start) and is_integer(finish) and is_list(ranges) do
    tuple = List.to_tuple(ranges)
    suppressed_in_doc?(%{tuple: tuple, count: tuple_size(tuple)}, prompt, start, finish)
  end

  def suppressed_with_ranges?(_prompt, _start, _finish, _ranges), do: false

  # -- truncation ----------------------------------------------------------

  defp truncate(prompt) do
    if byte_size(prompt) <= @max_prompt_bytes do
      prompt
    else
      prefix = :binary.part(prompt, 0, @max_prompt_bytes)
      trim_trailing_incomplete(prefix)
    end
  end

  defp trim_trailing_incomplete(prefix) do
    if String.valid?(prefix) do
      prefix
    else
      trim_trailing_incomplete(:binary.part(prefix, 0, byte_size(prefix) - 1))
    end
  end

  # -- predicates ----------------------------------------------------------

  defp boundary?(binary, offset) when offset == 0, do: offset <= byte_size(binary)

  defp boundary?(binary, offset) when is_integer(offset) and offset > 0 do
    size = byte_size(binary)

    cond do
      offset > size -> false
      offset == size -> true
      continuation?(:binary.at(binary, offset)) -> false
      true -> starts_character?(binary, offset)
    end
  end

  defp boundary?(_binary, _offset), do: false

  defp continuation?(byte) when byte in 0x80..0xBF, do: true
  defp continuation?(_byte), do: false

  defp starts_character?(binary, offset) do
    trailing = count_trailing_continuations(binary, offset - 1, 0)

    if trailing > 3 do
      false
    else
      leading_pos = offset - 1 - trailing
      leading = :binary.at(binary, leading_pos)
      trailing + 1 == expected_length(leading)
    end
  end

  defp count_trailing_continuations(_binary, pos, acc) when pos < 0 or acc >= 4, do: acc

  defp count_trailing_continuations(binary, pos, acc) do
    if continuation?(:binary.at(binary, pos)) do
      count_trailing_continuations(binary, pos - 1, acc + 1)
    else
      acc
    end
  end

  defp expected_length(byte) when byte in 0x00..0x7F, do: 1
  defp expected_length(byte) when byte in 0xC2..0xDF, do: 2
  defp expected_length(byte) when byte in 0xE0..0xEF, do: 3
  defp expected_length(byte) when byte in 0xF0..0xF4, do: 4
  defp expected_length(_byte), do: 1

  def escaped?(prompt, start) when start > 0 do
    rem(count_backslashes(prompt, start - 1, 0), 2) == 1
  end

  def escaped?(_prompt, _start), do: false

  def count_backslashes(prompt, idx, acc) when idx >= 0 do
    if :binary.at(prompt, idx) == ?\\ do
      count_backslashes(prompt, idx - 1, acc + 1)
    else
      acc
    end
  end

  def count_backslashes(_prompt, _idx, acc), do: acc

  defp email_context?(prompt, start) when start > 0 do
    size = byte_size(prompt)

    if start < size and :binary.at(prompt, start) == ?@ do
      email_local?(:binary.at(prompt, start - 1))
    else
      false
    end
  end

  defp email_context?(_prompt, _start), do: false

  # A trigger is `@` or the opening `{{` of a variable reference. A lone `{`
  # is not a trigger, so an escaped `{` alone never suppresses.
  defp mention_trigger?(prompt, start, size) do
    c = :binary.at(prompt, start)

    cond do
      c == ?@ -> true
      c == ?{ and start + 1 < size and :binary.at(prompt, start + 1) == ?{ -> true
      true -> false
    end
  end

  defp email_local?(c) when c in ?a..?z or c in ?A..?Z or c in ?0..?9, do: true
  defp email_local?(c) when c in [?., ?_, ?%, ?+, ?-], do: true
  defp email_local?(_), do: false

  # Sorted disjoint ranges: binary search for the first range with re > start.
  defp overlaps_sorted?(tuple, count, start, finish) when count > 0 do
    case first_covering(tuple, count, start, 0, count) do
      nil -> false
      idx -> overlaps_from?(tuple, count, idx, start, finish)
    end
  end

  defp overlaps_sorted?(_tuple, _count, _start, _finish), do: false

  defp first_covering(_tuple, count, _start, lo, hi) when lo >= hi or lo >= count, do: nil

  defp first_covering(tuple, count, start, lo, hi) do
    hi = min(hi, count)

    if lo >= hi do
      nil
    else
      mid = div(lo + hi, 2)
      {_rs, re} = elem(tuple, mid)

      if re <= start do
        first_covering(tuple, count, start, mid + 1, hi)
      else
        case first_covering(tuple, count, start, lo, mid) do
          nil -> mid
          earlier -> earlier
        end
      end
    end
  end

  defp overlaps_from?(_tuple, count, idx, _start, _finish) when idx >= count, do: false

  defp overlaps_from?(tuple, count, idx, start, finish) do
    {rs, re} = elem(tuple, idx)

    cond do
      rs >= finish -> false
      start < re and finish > rs -> true
      true -> overlaps_from?(tuple, count, idx + 1, start, finish)
    end
  end

  # Merge two sorted disjoint lists into one sorted disjoint list, merging
  # overlapping (not merely adjacent) ranges.
  defp merge_sorted(left, right) do
    merge_sorted(left, right, []) |> Enum.reverse()
  end

  defp merge_sorted([], [], acc), do: acc
  defp merge_sorted([], [r | rs], acc), do: merge_sorted([], rs, push_merged(r, acc))
  defp merge_sorted([l | ls], [], acc), do: merge_sorted(ls, [], push_merged(l, acc))

  defp merge_sorted([l | ls] = left, [r | rs] = right, acc) do
    if elem(l, 0) <= elem(r, 0) do
      merge_sorted(ls, right, push_merged(l, acc))
    else
      merge_sorted(left, rs, push_merged(r, acc))
    end
  end

  defp push_merged(range, []), do: [range]

  defp push_merged({s, e}, [{ps, pe} | rest] = acc) do
    if s < pe do
      [{ps, max(pe, e)} | rest]
    else
      [{s, e} | acc]
    end
  end

  # Monotonic cursor over a sorted disjoint tuple: skip ranges ending at or
  # before `pos`. Returns the index of the first range that could contain pos.
  def advance_idx(_tuple, count, idx, _pos) when idx >= count, do: idx

  def advance_idx(tuple, count, idx, pos) do
    {_rs, re} = elem(tuple, idx)

    if re <= pos do
      advance_idx(tuple, count, idx + 1, pos)
    else
      idx
    end
  end

  def containing_at?(tuple, count, idx, pos) when idx < count do
    {rs, re} = elem(tuple, idx)
    pos >= rs and pos < re
  end

  def containing_at?(_tuple, _count, _idx, _pos), do: false

  def range_end_at(tuple, idx) do
    {_rs, re} = elem(tuple, idx)
    re
  end

  # -- fenced code ---------------------------------------------------------

  defp fenced_ranges(prompt) do
    size = byte_size(prompt)
    lines = String.split(prompt, "\n")
    {ranges, open, _offset} = scan_fence_lines(lines, 0, nil, [])

    ranges =
      case open do
        nil -> ranges
        {_char, _width, fence_start} -> [{fence_start, size} | ranges]
      end

    ranges |> Enum.reverse() |> Enum.sort()
  end

  defp scan_fence_lines([], offset, open, acc), do: {acc, open, offset}

  defp scan_fence_lines([line | rest], offset, open, acc) do
    line_start = offset
    line_end = offset + byte_size(line)
    next_offset = line_end + 1

    case parse_fence_line(line) do
      nil ->
        scan_fence_lines(rest, next_offset, open, acc)

      {char, width} ->
        case open do
          nil ->
            if char == ?` and rest_contains_backtick?(line, width) do
              scan_fence_lines(rest, next_offset, nil, acc)
            else
              scan_fence_lines(rest, next_offset, {char, width, line_start}, acc)
            end

          {open_char, open_width, fence_start} ->
            if char == open_char and width >= open_width and fence_rest_blank?(line, width) do
              scan_fence_lines(rest, next_offset, nil, [{fence_start, line_end} | acc])
            else
              scan_fence_lines(rest, next_offset, open, acc)
            end
        end
    end
  end

  # Returns {fence_char, fence_width} when the line (without "\n") is a
  # candidate fence marker with 0-3 leading spaces, else nil.
  defp parse_fence_line(line) do
    size = byte_size(line)
    indent = count_leading_spaces(line, 0)

    cond do
      indent > 3 ->
        nil

      indent >= size ->
        nil

      true ->
        c = :binary.at(line, indent)

        if c != ?` and c != ?~ do
          nil
        else
          width = count_run(line, size, indent, c)
          if width >= 3, do: {c, width}, else: nil
        end
    end
  end

  def count_leading_spaces(line, acc) do
    if acc < byte_size(line) and :binary.at(line, acc) == ?\s do
      count_leading_spaces(line, acc + 1)
    else
      acc
    end
  end

  defp count_run(line, size, pos, byte) do
    do_count_run(line, size, pos, byte, 0)
  end

  defp do_count_run(_line, size, pos, _byte, acc) when pos + acc >= size, do: acc

  defp do_count_run(line, size, pos, byte, acc) do
    if :binary.at(line, pos + acc) == byte do
      do_count_run(line, size, pos, byte, acc + 1)
    else
      acc
    end
  end

  defp rest_contains_backtick?(line, width) do
    indent = count_leading_spaces(line, 0)
    start = indent + width
    size = byte_size(line)

    if start >= size do
      false
    else
      rest = :binary.part(line, start, size - start)
      :binary.match(rest, "`") != :nomatch
    end
  end

  defp fence_rest_blank?(line, width) do
    indent = count_leading_spaces(line, 0)
    start = indent + width
    size = byte_size(line)

    if start >= size do
      true
    else
      rest = :binary.part(line, start, size - start)
      rest_blank?(rest, 0)
    end
  end

  defp rest_blank?(rest, idx) when idx >= byte_size(rest), do: true

  defp rest_blank?(rest, idx) do
    c = :binary.at(rest, idx)

    if c == ?\s or c == ?\t or c == ?\r do
      rest_blank?(rest, idx + 1)
    else
      false
    end
  end

  # -- inline code ---------------------------------------------------------

  defp inline_code_ranges(prompt, fenced_tuple, fenced_count) do
    size = byte_size(prompt)

    do_inline(prompt, size, fenced_tuple, fenced_count, 0, 0, [])
    |> Enum.reverse()
  end

  defp do_inline(_prompt, size, _tuple, _count, _idx, pos, acc) when pos >= size, do: acc

  defp do_inline(prompt, size, tuple, count, idx, pos, acc) do
    idx = advance_idx(tuple, count, idx, pos)

    {next, ranges} =
      cond do
        containing_at?(tuple, count, idx, pos) ->
          {range_end_at(tuple, idx), acc}

        :binary.at(prompt, pos) != ?` ->
          {pos + 1, acc}

        true ->
          width = run_length_at(prompt, size, pos, ?`)
          after_open = pos + width

          close =
            !escaped?(prompt, pos) &&
              find_closing_run(prompt, size, tuple, count, idx, after_open, width)

          inline_span(prompt, pos, after_open, close, width, acc)
      end

    do_inline(prompt, size, tuple, count, idx, next, ranges)
  end

  defp inline_span(prompt, pos, after_open, close, width, acc) when is_integer(close) do
    inner = binary_part(prompt, after_open, close - after_open)

    if String.trim(inner) != "" and not blank_line_inside?(inner) do
      {close + width, [{pos, close + width} | acc]}
    else
      {after_open, acc}
    end
  end

  defp inline_span(_prompt, _pos, after_open, _close, _width, acc), do: {after_open, acc}

  # A blank line (or whitespace-only line) inside the span breaks it, while a
  # single newline is fine. Backslash escapes stay literal inside code.
  # CRLF counts as one line ending; matching consumes it atomically so a
  # single CRLF never reads as two breaks.
  def blank_line_inside?(inner) do
    blank_line_at?(inner, byte_size(inner), 0)
  end

  defp blank_line_at?(_inner, size, pos) when pos >= size, do: false

  defp blank_line_at?(inner, size, pos) do
    case line_break_len(inner, size, pos) do
      0 ->
        blank_line_at?(inner, size, pos + 1)

      len ->
        after_pos = skip_inline_spaces(inner, size, pos + len)

        case line_break_len(inner, size, after_pos) do
          0 -> blank_line_at?(inner, size, pos + len)
          _ -> true
        end
    end
  end

  defp line_break_len(_bin, size, pos) when pos >= size, do: 0

  defp line_break_len(bin, size, pos) do
    case :binary.at(bin, pos) do
      ?\r when pos + 1 < size ->
        if :binary.at(bin, pos + 1) == ?\n, do: 2, else: 1

      ?\r ->
        1

      ?\n ->
        1

      _ ->
        0
    end
  end

  defp skip_inline_spaces(_bin, size, pos) when pos >= size, do: pos

  defp skip_inline_spaces(bin, size, pos) do
    case :binary.at(bin, pos) do
      ?\s -> skip_inline_spaces(bin, size, pos + 1)
      ?\t -> skip_inline_spaces(bin, size, pos + 1)
      _ -> pos
    end
  end

  def paragraph_break_len(bin, size, pos) do
    case line_break_len(bin, size, pos) do
      0 ->
        0

      len1 ->
        second = skip_inline_spaces(bin, size, pos + len1)

        case line_break_len(bin, size, second) do
          0 -> 0
          len2 -> second + len2 - pos
        end
    end
  end

  defp run_length_at(prompt, size, pos, byte) do
    do_run_length_at(prompt, size, pos, byte, 0)
  end

  defp do_run_length_at(_prompt, size, pos, _byte, acc) when pos + acc >= size, do: acc

  defp do_run_length_at(prompt, size, pos, byte, acc) do
    if :binary.at(prompt, pos + acc) == byte do
      do_run_length_at(prompt, size, pos, byte, acc + 1)
    else
      acc
    end
  end

  defp find_closing_run(prompt, size, tuple, count, idx, from, n) do
    do_find_closing(prompt, size, tuple, count, advance_idx(tuple, count, idx, from), from, n)
  end

  defp do_find_closing(_prompt, size, _tuple, _count, _idx, pos, _n) when pos >= size, do: nil

  defp do_find_closing(prompt, size, tuple, count, idx, pos, n) do
    idx = advance_idx(tuple, count, idx, pos)

    cond do
      idx < count and containing_at?(tuple, count, idx, pos) ->
        nil

      :binary.at(prompt, pos) == ?` and (pos == 0 or :binary.at(prompt, pos - 1) != ?`) ->
        m = run_length_at(prompt, size, pos, ?`)

        # Backslash escapes are literal inside code spans, so any equal-width
        # run closes, even one preceded by a backslash.
        if m == n do
          pos
        else
          do_find_closing(prompt, size, tuple, count, idx, pos + m, n)
        end

      true ->
        do_find_closing(prompt, size, tuple, count, idx, pos + 1, n)
    end
  end
end
