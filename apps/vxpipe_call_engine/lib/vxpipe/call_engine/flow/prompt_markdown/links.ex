defmodule Vxpipe.CallEngine.Flow.PromptMarkdown.Links do
  @moduledoc false
  import Vxpipe.CallEngine.Flow.PromptMarkdown,
    only: [
      advance_idx: 4,
      blank_line_inside?: 1,
      paragraph_break_len: 3,
      containing_at?: 4,
      range_end_at: 2,
      escaped?: 2,
      count_leading_spaces: 2,
      count_backslashes: 3
    ]

  # -- links ---------------------------------------------------------------

  def link_url_ranges(prompt, blocked_tuple, blocked_count) do
    size = byte_size(prompt)

    do_links(prompt, size, blocked_tuple, blocked_count, 0, 0, 0, [])
    |> Enum.reverse()
  end

  defp do_links(_prompt, size, _tuple, _count, _idx, pos, _open, acc) when pos >= size, do: acc

  defp do_links(prompt, size, tuple, count, idx, pos, open, acc) do
    idx = advance_idx(tuple, count, idx, pos)

    cond do
      idx < count and containing_at?(tuple, count, idx, pos) ->
        range_end = range_end_at(tuple, idx)
        skipped = :binary.part(prompt, pos, range_end - pos)
        new_open = if blank_line_inside?(skipped), do: 0, else: open
        do_links(prompt, size, tuple, count, idx, range_end, new_open, acc)

      paragraph_break_len(prompt, size, pos) > 0 ->
        len = paragraph_break_len(prompt, size, pos)
        do_links(prompt, size, tuple, count, idx, pos + len, 0, acc)

      true ->
        handle_link_pos(prompt, size, tuple, count, idx, pos, open, acc)
    end
  end

  defp handle_link_pos(prompt, size, tuple, count, idx, pos, open, acc) do
    c = :binary.at(prompt, pos)

    cond do
      c == ?[ and not escaped?(prompt, pos) ->
        do_links(prompt, size, tuple, count, idx, pos + 1, open + 1, acc)

      c == ?] and not escaped?(prompt, pos) ->
        handle_close_bracket(prompt, size, tuple, count, idx, pos, open, acc)

      true ->
        do_links(prompt, size, tuple, count, idx, pos + 1, open, acc)
    end
  end

  defp handle_close_bracket(prompt, size, tuple, count, idx, pos, open, acc) do
    if pos + 1 < size and :binary.at(prompt, pos + 1) == ?( do
      if open > 0 do
        case parse_link(prompt, size, pos + 2) do
          {:ok, url_start, url_end, close_paren} ->
            acc =
              if url_start < url_end do
                [{url_start, url_end} | acc]
              else
                acc
              end

            # Continue after the closing paren, keeping the monotonic cursor:
            # the cursor only moves forward because close_paren >= pos.
            do_links(prompt, size, tuple, count, idx, close_paren + 1, open - 1, acc)

          :error ->
            do_links(prompt, size, tuple, count, idx, pos + 1, open - 1, acc)
        end
      else
        do_links(prompt, size, tuple, count, idx, pos + 1, open, acc)
      end
    else
      new_open = if open > 0, do: open - 1, else: 0
      do_links(prompt, size, tuple, count, idx, pos + 1, new_open, acc)
    end
  end

  defp parse_link(_prompt, size, dest_start) when dest_start >= size, do: :error

  defp parse_link(prompt, size, dest_start) do
    pos = skip_spaces(prompt, size, dest_start)

    cond do
      pos >= size -> :error
      :binary.at(prompt, pos) == ?< -> parse_angle_link(prompt, size, pos)
      true -> parse_bare_link(prompt, size, pos, pos, 0)
    end
  end

  defp parse_angle_link(prompt, size, dest_start) do
    with gt when is_integer(gt) <- find_angle_end(prompt, size, dest_start + 1),
         {:ok, close} <- validate_link_tail(prompt, size, gt + 1) do
      {:ok, dest_start + 1, gt, close}
    else
      _ -> :error
    end
  end

  defp find_angle_end(_prompt, size, pos) when pos >= size, do: nil

  defp find_angle_end(prompt, size, pos) do
    c = :binary.at(prompt, pos)

    cond do
      c == ?\n or c == ?\r -> nil
      c == ?\\ and pos + 1 < size -> find_angle_end(prompt, size, pos + 2)
      c == ?> -> pos
      true -> find_angle_end(prompt, size, pos + 1)
    end
  end

  defp skip_spaces(_prompt, size, pos) when pos >= size, do: pos

  defp skip_spaces(prompt, size, pos) do
    c = :binary.at(prompt, pos)

    if c == ?\s or c == ?\t do
      skip_spaces(prompt, size, pos + 1)
    else
      pos
    end
  end

  defp parse_bare_link(_prompt, size, _dest_start, pos, _depth) when pos >= size, do: :error

  defp parse_bare_link(prompt, size, dest_start, pos, depth) do
    c = :binary.at(prompt, pos)

    cond do
      c == ?\\ ->
        if pos + 1 >= size do
          :error
        else
          parse_bare_link(prompt, size, dest_start, pos + 2, depth)
        end

      c == ?( ->
        parse_bare_link(prompt, size, dest_start, pos + 1, depth + 1)

      c == ?) ->
        if depth == 0 do
          {:ok, dest_start, pos, pos}
        else
          parse_bare_link(prompt, size, dest_start, pos + 1, depth - 1)
        end

      c == ?\n or c == ?\r ->
        :error

      c == ?\s or c == ?\t ->
        case validate_link_tail(prompt, size, pos) do
          {:ok, close_paren} -> {:ok, dest_start, pos, close_paren}
          :error -> :error
        end

      c < 0x20 ->
        :error

      true ->
        parse_bare_link(prompt, size, dest_start, pos + 1, depth)
    end
  end

  defp validate_link_tail(prompt, size, pos) do
    after_spaces = skip_spaces(prompt, size, pos)

    cond do
      after_spaces >= size ->
        :error

      :binary.at(prompt, after_spaces) == ?) ->
        {:ok, after_spaces}

      :binary.at(prompt, after_spaces) == ?" ->
        case find_quoted_end(prompt, size, after_spaces + 1, ?") do
          nil -> :error
          qend -> check_close(prompt, size, qend + 1)
        end

      :binary.at(prompt, after_spaces) == ?' ->
        case find_quoted_end(prompt, size, after_spaces + 1, ?') do
          nil -> :error
          qend -> check_close(prompt, size, qend + 1)
        end

      :binary.at(prompt, after_spaces) == ?( ->
        case find_paren_title_end(prompt, size, after_spaces + 1) do
          nil -> :error
          pend -> check_close(prompt, size, pend + 1)
        end

      true ->
        :error
    end
  end

  defp check_close(prompt, size, pos) do
    after_spaces = skip_spaces(prompt, size, pos)

    if after_spaces < size and :binary.at(prompt, after_spaces) == ?) do
      {:ok, after_spaces}
    else
      :error
    end
  end

  defp find_quoted_end(_prompt, size, pos, _q) when pos >= size, do: nil

  defp find_quoted_end(prompt, size, pos, q) do
    c = :binary.at(prompt, pos)

    cond do
      c == ?\n or c == ?\r -> nil
      c == ?\\ and pos + 1 < size -> find_quoted_end(prompt, size, pos + 2, q)
      c == q -> pos
      true -> find_quoted_end(prompt, size, pos + 1, q)
    end
  end

  defp find_paren_title_end(_prompt, size, pos) when pos >= size, do: nil

  defp find_paren_title_end(prompt, size, pos) do
    c = :binary.at(prompt, pos)

    cond do
      c == ?\n or c == ?\r -> nil
      c == ?\\ and pos + 1 < size -> find_paren_title_end(prompt, size, pos + 2)
      c == ?) -> pos
      true -> find_paren_title_end(prompt, size, pos + 1)
    end
  end

  # -- autolinks -----------------------------------------------------------

  # Bare `<absolute-uri>` autolinks; only the inner destination stays literal,
  # mirroring inline link destinations.
  def autolink_ranges(prompt, blocked_tuple, blocked_count) do
    size = byte_size(prompt)

    do_autolinks(prompt, size, blocked_tuple, blocked_count, 0, 0, [])
    |> Enum.reverse()
  end

  defp do_autolinks(_prompt, size, _tuple, _count, _idx, pos, acc) when pos >= size, do: acc

  defp do_autolinks(prompt, size, tuple, count, idx, pos, acc) do
    idx = advance_idx(tuple, count, idx, pos)

    if idx < count and containing_at?(tuple, count, idx, pos) do
      do_autolinks(prompt, size, tuple, count, idx, range_end_at(tuple, idx), acc)
    else
      if :binary.at(prompt, pos) == ?< and not escaped?(prompt, pos) do
        case parse_autolink(prompt, size, pos) do
          {:ok, url_start, url_end, gt_pos} ->
            acc =
              if url_start < url_end do
                [{url_start, url_end} | acc]
              else
                acc
              end

            do_autolinks(prompt, size, tuple, count, idx, gt_pos + 1, acc)

          :error ->
            do_autolinks(prompt, size, tuple, count, idx, pos + 1, acc)
        end
      else
        do_autolinks(prompt, size, tuple, count, idx, pos + 1, acc)
      end
    end
  end

  defp parse_autolink(prompt, size, lt_pos) do
    case find_autolink_end(prompt, size, lt_pos + 1) do
      nil ->
        :error

      gt_pos ->
        url_start = lt_pos + 1

        if url_start < gt_pos and
             autolink_content?(prompt, url_start, gt_pos) do
          {:ok, url_start, gt_pos, gt_pos}
        else
          :error
        end
    end
  end

  defp find_autolink_end(_prompt, size, pos) when pos >= size, do: nil

  defp find_autolink_end(prompt, size, pos) do
    c = :binary.at(prompt, pos)

    cond do
      c == ?\n or c == ?\r -> nil
      c == ?\\ and pos + 1 < size -> find_autolink_end(prompt, size, pos + 2)
      c == ?> -> pos
      true -> find_autolink_end(prompt, size, pos + 1)
    end
  end

  # Absolute-URI autolink content: no whitespace, controls or brackets, with a
  # valid `scheme:` prefix.
  defp autolink_content?(prompt, start, finish) do
    autolink_bytes_ok?(prompt, start, finish) and uri_scheme?(prompt, start, finish)
  end

  defp autolink_bytes_ok?(_prompt, pos, finish) when pos >= finish, do: true

  defp autolink_bytes_ok?(prompt, pos, finish) do
    c = :binary.at(prompt, pos)

    if c > 0x20 and c != 0x7F and c != ?< and c != ?> do
      autolink_bytes_ok?(prompt, pos + 1, finish)
    else
      false
    end
  end

  defp uri_scheme?(prompt, start, finish) do
    if start >= finish do
      false
    else
      first = :binary.at(prompt, start)
      alpha? = (first >= ?a and first <= ?z) or (first >= ?A and first <= ?Z)
      if alpha?, do: scheme_rest?(prompt, start + 1, finish), else: false
    end
  end

  defp scheme_rest?(prompt, pos, finish) when pos < finish do
    c = :binary.at(prompt, pos)

    cond do
      c == ?: ->
        true

      (c >= ?a and c <= ?z) or (c >= ?A and c <= ?Z) or (c >= ?0 and c <= ?9) or
          c in [?+, ?., ?-] ->
        scheme_rest?(prompt, pos + 1, finish)

      true ->
        false
    end
  end

  defp scheme_rest?(_prompt, _pos, _finish), do: false

  # -- link reference definitions ------------------------------------------

  # `[label]: destination` lines; only the destination stays literal.
  def refdef_ranges(prompt, blocked_tuple, blocked_count) do
    lines = String.split(prompt, "\n")

    do_refdefs(lines, 0, blocked_tuple, blocked_count, 0, [])
    |> Enum.reverse()
  end

  defp do_refdefs([], _offset, _tuple, _count, _idx, acc), do: acc

  defp do_refdefs([line | rest], offset, tuple, count, idx, acc) do
    next_offset = offset + byte_size(line) + 1
    idx = advance_idx(tuple, count, idx, offset)

    case parse_refdef_line(line) do
      {:ok, bracket_pos, url_start, url_end} ->
        abs_bracket = offset + bracket_pos
        idx = advance_idx(tuple, count, idx, abs_bracket)

        if idx < count and containing_at?(tuple, count, idx, abs_bracket) do
          do_refdefs(rest, next_offset, tuple, count, idx, acc)
        else
          acc =
            if url_start < url_end do
              [{offset + url_start, offset + url_end} | acc]
            else
              acc
            end

          do_refdefs(rest, next_offset, tuple, count, idx, acc)
        end

      :error ->
        do_refdefs(rest, next_offset, tuple, count, idx, acc)
    end
  end

  defp parse_refdef_line(line) do
    size = byte_size(line)
    indent = count_leading_spaces(line, 0)

    cond do
      indent > 3 -> :error
      indent >= size -> :error
      :binary.at(line, indent) != ?[ -> :error
      escaped_in_line?(line, indent) -> :error
      true -> parse_refdef_label(line, size, indent)
    end
  end

  defp escaped_in_line?(line, pos) when pos > 0 do
    rem(count_backslashes(line, pos - 1, 0), 2) == 1
  end

  defp escaped_in_line?(_line, _pos), do: false

  defp parse_refdef_label(line, size, open_pos) do
    case find_byte(line, size, open_pos + 1, ?]) do
      nil ->
        :error

      close_pos when close_pos == open_pos + 1 ->
        :error

      close_pos ->
        if close_pos + 1 >= size or :binary.at(line, close_pos + 1) != ?: do
          :error
        else
          parse_refdef_dest(line, size, skip_line_spaces(line, size, close_pos + 2))
        end
    end
  end

  defp find_byte(_line, size, pos, _byte) when pos >= size, do: nil

  defp find_byte(line, size, pos, byte) do
    if :binary.at(line, pos) == byte do
      pos
    else
      find_byte(line, size, pos + 1, byte)
    end
  end

  defp skip_line_spaces(_line, size, pos) when pos >= size, do: pos

  defp skip_line_spaces(line, size, pos) do
    c = :binary.at(line, pos)

    if c == ?\s or c == ?\t or c == ?\r do
      skip_line_spaces(line, size, pos + 1)
    else
      pos
    end
  end

  defp parse_refdef_dest(_line, size, pos) when pos >= size, do: :error

  defp parse_refdef_dest(line, size, pos) do
    # bracket_pos is the line-relative `[` offset, recovered from the caller by
    # re-scanning: the label parse already validated it, so recompute cheaply.
    open_pos = refdef_open_pos(line)

    if :binary.at(line, pos) == ?< do
      case find_byte(line, size, pos + 1, ?>) do
        nil ->
          :error

        gt_pos ->
          check_refdef_tail(
            line,
            size,
            skip_line_spaces(line, size, gt_pos + 1),
            open_pos,
            pos + 1,
            gt_pos
          )
      end
    else
      case scan_bare_dest(line, size, pos, pos, 0) do
        {:ok, url_end} ->
          check_refdef_tail(line, size, url_end, open_pos, pos, url_end)

        :error ->
          :error
      end
    end
  end

  defp refdef_open_pos(line) do
    count_leading_spaces(line, 0)
  end

  defp scan_bare_dest(_line, size, _start, pos, _depth) when pos >= size, do: {:ok, pos}

  defp scan_bare_dest(line, size, start, pos, depth) do
    c = :binary.at(line, pos)

    cond do
      c == ?\\ and pos + 1 < size -> scan_bare_dest(line, size, start, pos + 2, depth)
      c == ?\\ -> :error
      c == ?\s or c == ?\t or c == ?\r -> {:ok, pos}
      c < 0x20 -> :error
      c == ?( -> scan_bare_dest(line, size, start, pos + 1, depth + 1)
      c == ?) and depth == 0 -> {:ok, pos}
      c == ?) -> scan_bare_dest(line, size, start, pos + 1, depth - 1)
      true -> scan_bare_dest(line, size, start, pos + 1, depth)
    end
  end

  defp check_refdef_tail(line, size, pos, open_pos, url_start, url_end) do
    tail = skip_line_spaces(line, size, pos)

    cond do
      tail >= size ->
        {:ok, open_pos, url_start, url_end}

      :binary.at(line, tail) == ?" ->
        refdef_title_end(line, size, tail, ?", open_pos, url_start, url_end)

      :binary.at(line, tail) == ?' ->
        refdef_title_end(line, size, tail, ?', open_pos, url_start, url_end)

      :binary.at(line, tail) == ?( ->
        case find_paren_title_end(line, size, tail + 1) do
          nil ->
            :error

          pend ->
            if skip_line_spaces(line, size, pend + 1) >= size do
              {:ok, open_pos, url_start, url_end}
            else
              :error
            end
        end

      true ->
        :error
    end
  end

  defp refdef_title_end(line, size, tail, quote, open_pos, url_start, url_end) do
    case find_quoted_end(line, size, tail + 1, quote) do
      nil ->
        :error

      qend ->
        if skip_line_spaces(line, size, qend + 1) >= size do
          {:ok, open_pos, url_start, url_end}
        else
          :error
        end
    end
  end
end
