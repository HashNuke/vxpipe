defmodule Vxpipe.Providers.Telnyx.SIPLogin do
  @moduledoc "Checks a saved login against the tenant's active SRTP credential connections."
  @invalid {:error, :invalid_sip_credentials}
  @unavailable {:error, :telnyx_connection_unavailable}

  def verify(%{"api_key" => key}, login, options) do
    page(key, login, options, 1)
  rescue
    _ -> @unavailable
  end

  defp page(key, login, options, number) do
    request =
      Keyword.merge(options,
        url: "https://api.telnyx.com/v2/credential_connections",
        params: [{"page[size]", 100}, {"page[number]", number}],
        auth: {:bearer, key},
        retry: false,
        redirect: false,
        receive_timeout: 5_000
      )

    case Req.get(request) do
      {:ok, %{status: 200, body: %{"data" => entries} = body}} when is_list(entries) ->
        case Enum.find(entries, &matches?(&1, login)) do
          %{"id" => id} when is_binary(id) -> {:ok, id}
          _ -> next_page(key, login, options, number, get_in(body, ["meta", "total_pages"]))
        end

      _ ->
        @unavailable
    end
  end

  defp next_page(key, login, options, number, pages)
       when is_integer(pages) and pages > number and number < 10,
       do: page(key, login, options, number + 1)

  defp next_page(_, _, _, number, pages) when is_integer(pages) and pages <= number, do: @invalid
  defp next_page(_, _, _, _, _), do: @unavailable

  defp matches?(
         %{
           "active" => true,
           "encrypted_media" => "SRTP",
           "user_name" => name,
           "password" => password
         },
         login
       )
       when is_binary(password) do
    name == login.username and Plug.Crypto.secure_compare(password, login.password)
  end

  defp matches?(_, _), do: false
end
