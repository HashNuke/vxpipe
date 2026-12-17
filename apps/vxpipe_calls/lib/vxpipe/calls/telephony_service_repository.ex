defmodule Vxpipe.Calls.TelephonyServiceRepository do
  @moduledoc """
  Neutral repository port for tenant carrier bindings and private authentication.

  Registration requires readable credentials and atomically enforces tenant-local names
  and globally unique ingress keys. Legacy bindings pin an exact tenant credential;
  scoped Telnyx applications resolve the consuming tenant's effective primary binding.
  Explicit scoped application IDs are unique; an absent ID inherits the platform default.
  `fetch` and `fetch_by_ingress` return stored
  metadata only; `resolve` fills the selected credential identity and authentication.
  Metadata for a scoped application has a credential name but no resolved ID or key.
  """

  alias Vxpipe.Calls.{ResolvedTelephonyService, TelephonyService}

  @callback platform_application(term()) :: {:ok, String.t() | nil} | {:error, atom()}
  @callback configure_platform_application(term(), String.t() | nil) :: :ok | {:error, atom()}
  @optional_callbacks platform_application: 1, configure_platform_application: 2

  @doc "Saves connection settings atomically; callback repositories must share this context."
  @callback with_configuration(term(), :platform | String.t(), (-> term())) :: term()
  @optional_callbacks with_configuration: 3

  @callback sip_accounts(term(), term()) :: :ok | {:ok, term()} | {:error, atom()}
  @optional_callbacks sip_accounts: 2

  @callback sip_credentials(
              term(),
              String.t(),
              String.t(),
              {:put, Vxpipe.Calls.SIPCredentials.t()} | {:fetch | :revoke, String.t()}
            ) ::
              {:ok, String.t() | Vxpipe.Calls.SIPCredentials.t()} | :ok | {:error, atom()}
  @callback sip_directory(term(), String.t(), String.t(), boolean()) ::
              {:ok, [map()]} | {:error, atom()}
  @optional_callbacks sip_credentials: 4, sip_directory: 4

  @callback register(term(), TelephonyService.t()) ::
              {:ok, TelephonyService.t()} | {:error, atom()}

  @doc "Edits only a scoped Telnyx application's ID and outbound number under its service/credential locks."
  @callback update_application(term(), String.t(), String.t(), map()) ::
              {:ok, TelephonyService.t()} | {:error, atom()}
  @optional_callbacks update_application: 4
  @callback fetch(term(), String.t(), String.t()) ::
              {:ok, TelephonyService.t()} | {:error, atom()}
  @callback fetch_by_ingress(term(), String.t()) ::
              {:ok, TelephonyService.t()} | {:error, atom()}

  @doc "Returns a scoped Telnyx application mapping; excludes legacy exact-ID bindings."
  @callback fetch_telnyx_application(term(), String.t()) ::
              {:ok, TelephonyService.t()} | {:error, atom()}

  @doc "Returns exactly one published incoming route's service within the requested scope."
  @callback fetch_telnyx_route(term(), :platform | {:tenant, String.t()}, String.t(), String.t()) ::
              {:ok, TelephonyService.t()} | {:error, atom()}
  @optional_callbacks fetch_telnyx_route: 4
  @callback resolve(term(), String.t(), String.t()) ::
              {:ok, ResolvedTelephonyService.t()} | {:error, atom()}

  @doc """
  Lock tenant services and selected credentials around a DB-only write callback.

  Each requirement has a name and error path. When it includes a `reference`, compare that
  complete stable identity with the locked service before invoking the callback. Compare every
  supplied reference, including repeated aliases; reuse locks without dropping mismatches.
  Repositories used by the callback must share this repository's transaction context.
  """
  @callback with_active(term(), String.t(), [map()], (-> term())) :: term()
end
