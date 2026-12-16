defmodule Vxpipe.CallEngine.DataRequest.WebhookLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.DataRequest.Webhook
  @moduletag :laws

  # Resolver exceptions and exits are mapped to :host_not_found inside
  # the linked lookup task. Only the current delivery budget may retry.
  laws "unavailable DNS can retry while rejected destinations stay closed" do
    law(outage(), expects: Webhook.resolution_error(:host_not_found) == :retry)
    law(timeout(), expects: Webhook.resolution_error(:timeout) == :retry)

    law(private_address(),
      expects: Webhook.resolution_error(:private) == {:error, :unsafe_destination}
    )
  end

  # Transport yields a final integer HTTP status. No redirect handling occurs below this policy.
  laws "webhook delivery acknowledgements" do
    law(acknowledge(), expects: Webhook.classify(202) == :accepted)
    law(no_redirect(), expects: Webhook.classify(307) == :rejected)
    law(retry_rate_limit(), expects: Webhook.classify(429) == :retry)
    law(retry_outage(), expects: Webhook.classify(503) == :retry)
  end
end
