import { useMemo, useState } from "react";
import { ConsoleTemplate } from "@pipecat-ai/voice-ui-kit";

import CreateRoomPage, { type RoomConnection } from "./CreateRoomPage";

const DEFAULT_OFFER_URL = "/api/rtvi/offer";

function offerUrl(sessionEndpoint: string): string {
  return sessionEndpoint || DEFAULT_OFFER_URL;
}

export default function SampleCaller() {
  const [connection, setConnection] = useState<RoomConnection>();
  const clientOptions = useMemo(
    () => ({
      enableCam: false,
      enableMic: true,
      callbacks: {
        onDisconnected: () => setConnection(undefined),
      },
    }),
    [],
  );

  if (!connection) {
    return <CreateRoomPage onCreated={setConnection} />;
  }

  return (
    <ConsoleTemplate
      key={connection.incarnationId}
      transportType="smallwebrtc"
      clientOptions={clientOptions}
      connectParams={{
        webrtcRequestParams: {
          endpoint: offerUrl(connection.session.transport.endpoint),
          requestData: connection.session.transport.request_data,
        },
      }}
      titleText="Voice acceptance"
      noBotVideo
    />
  );
}
