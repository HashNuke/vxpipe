defmodule Vxpipe.Console.RecordingAdmissionLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws

  # Model the writer installed at Gateway startup. Console mounts later and
  # cannot update a listener's snapshot. Runtime tests cover the config reader,
  # actual listener specs, explicit backend overrides and room startup.
  def gateway_writer?(persistence, storage), do: persistence and storage

  def capture?(writer, ingress, request) do
    writer and ingress == :inherit and request == true
  end

  laws "a Gateway listener can record an opted-in call before Console starts" do
    law(configured(), expects: capture?(gateway_writer?(true, true), :inherit, true))

    law(no_storage(request),
      expects: not capture?(gateway_writer?(true, false), :inherit, request)
    )

    law(no_persistence(request),
      expects: not capture?(gateway_writer?(false, true), :inherit, request)
    )

    law(denial(request), expects: not capture?(gateway_writer?(true, true), :deny, request))
    law(unspecified(), expects: not capture?(gateway_writer?(true, true), :inherit, :inherit))
    law(opt_out(), expects: not capture?(gateway_writer?(true, true), :inherit, false))
  end
end
