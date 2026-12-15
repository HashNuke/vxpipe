# `live_long` tests are billed long sessions; only their own tags select them.
# Hosted catalog tests use only their live tag: --include integration must not select them.
ExUnit.start(
  exclude: [
    :laws,
    :integration,
    :live_providers,
    :live_long,
    :live_sip_mixed,
    :live_sip_restart,
    :live_sip_startup,
    :live_integrations_directory
  ]
)
