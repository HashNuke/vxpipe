defmodule Vxpipe.Persistence.TenantWebhookKeysLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Persistence.TenantWebhookKeys
  @moduletag :laws

  # Under a tenant row lock, the repository compares the operator's version
  # with the stored version. A generation has a current key and at most one old key.
  laws "only a current view can start or end the two-key overlap" do
    law(stale(operation, count), expects: not TenantWebhookKeys.allowed?(operation, false, count))
    law(start(), expects: TenantWebhookKeys.allowed?(:rotate, true, 1))
    law(no_lost_predecessor(), expects: not TenantWebhookKeys.allowed?(:rotate, true, 2))
    law(finish(), expects: TenantWebhookKeys.allowed?(:retire, true, 2))
    law(no_current_retirement(), expects: not TenantWebhookKeys.allowed?(:retire, true, 1))
  end

  # The batch updates an existing locked row with exactly these returned fields.
  laws "installation key changes preserve signing identity and generation" do
    law(envelope_only(),
      expects: TenantWebhookKeys.update_fields(:reencrypt) === [:key_id, :ciphertext]
    )
  end
end
