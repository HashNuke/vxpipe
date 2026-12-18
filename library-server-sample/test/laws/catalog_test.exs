defmodule Library.CatalogTest do
  use ExUnit.Case
  use Lynx.Case

  # Python tests cover splitting and case folding. Model the two fields after parsing.
  laws "title by author search" do
    law(both_match(), expects: Library.Model.book?(true, true))
    law(wrong_author(), expects: not Library.Model.book?(true, false))
    law(wrong_title(), expects: not Library.Model.book?(false, true))
    law(neither_matches(), expects: not Library.Model.book?(false, false))
  end
end
