import { FlowEditor } from "../flowEditor/flow-editor";
import { pageSnapshot } from "../flowEditor/page-fixtures";
import {
  storyPhoneNumbers,
  storyTelnyx,
  storyTwilio,
  storyTwilioNumbers,
} from "../flowEditor/phone-number-fixtures";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import { VoiceCatalogContext } from "../voiceCatalog";
import { storyVoiceCatalog } from "../voiceCatalogFixtures";
import { libraryId, type SampleAccount } from "./sampleAccounts";
import type { PhoneNumberLoader } from "../flowEditor/inspectorTypes";
const loadNumbers: PhoneNumberLoader = (service, ...args) =>
  (service === storyTwilio.key ? storyTwilioNumbers : storyPhoneNumbers)(service, ...args);

export function SipFlow({
  accounts,
  back,
  twilioConnected,
  telnyxEntry,
  connectedTransfer,
}: {
  accounts: SampleAccount[];
  back: () => void;
  twilioConnected: boolean;
  telnyxEntry: boolean;
  connectedTransfer: boolean;
}) {
  const asteriskAccounts = accounts.map(({ id, name, extension }) => {
    return { id, extension, name, service:"asterisk_" + id };
  });
  const library = asteriskAccounts.find(account => account.id === libraryId)!;
  const services = twilioConnected ? [storyTelnyx, storyTwilio] : [storyTelnyx];
  const snapshot = pageSnapshot("default");
  snapshot.saved = { flowId: "library", revision: 3, publishedRevision: null };
  snapshot.document.flowDefinition.name = "Library enquiries";
  snapshot.document.flowDefinition.participants = {
    caller: {
      type: "human",
      name: "Member",
      connection: {
        ...(telnyxEntry ? { service:"telnyx", number:"+15550001000" } : {
          service:library.service, connection_type:"sip" as const, sip_credential_id:library.id,
        }),
        mode: "receive",
        admission: "start_call",
      },
    },
    intake: {
      type: "agent",
      name: "Librarian",
      prompt:
        "Help the member with their library account. Answer questions about opening hours and explain how to renew borrowed books.",
    },
  };
  if (connectedTransfer) {
    snapshot.document.flowDefinition.participants.desk = {
      type: "human",
      name: "Front desk",
      connection: {
        service: "telnyx",
        mode: "dial",
        admission: "transfer",
        number: "+12025550183",
        caller_id: { type: "incoming_number" },
      },
    };
    const agent = snapshot.document.flowDefinition.participants.intake;
    if (agent?.type === "agent") agent.transfers = ["desk"];
  }
  delete snapshot.document.flowDefinition.call_variables;
  return (
    <VoiceCatalogContext.Provider value={storyVoiceCatalog}>
      <FlowEditor
        snapshot={snapshot}
        catalog={modelCatalogFixture}
        lookups={{
          asteriskAccounts,
          phoneNumbers: loadNumbers,
          telephonyServices: services,
          credentialNames: {},
          mcpIntegrations: [],
        }}
        backHref="#integrations"
        servicesHref="#integrations"
        onNavigate={back}
        onReload={async () => snapshot}
        execute={async (request) =>
          request.action === "publish"
            ? { status: 200, revision: request.revision }
            : { status: 201, revision: (request.revision ?? 0) + 1, flowId: request.flowId }
        }
      />
    </VoiceCatalogContext.Provider>
  );
}
