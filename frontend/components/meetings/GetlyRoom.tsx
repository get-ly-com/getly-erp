import '@livekit/components-styles';
import { LiveKitRoom, PreJoin, RoomAudioRenderer, VideoConference } from '@livekit/components-react';
import type { LocalUserChoices } from '@livekit/components-react';
import { DisconnectReason, MediaDeviceFailure } from 'livekit-client';
import { useState } from 'react';
import s from '@/styles/meetingRoom.module.css';

// The Getly Meetings call itself, on LiveKit. Browser only (the pages load it with ssr: false).
// First a check-in screen with camera and microphone preview and device pick, then the call.
// getToken is asked only when the person presses Join, with the name they chose.

export type JoinTicket = { url: string; token: string };

// Camera and microphone problems in plain words
const failureText = (failure?: MediaDeviceFailure) => {
  if (failure === MediaDeviceFailure.PermissionDenied)
    return 'Your browser blocked the camera or microphone. Allow them from the icon in the address bar, then try again, or join with them turned off.';
  if (failure === MediaDeviceFailure.NotFound)
    return 'No camera or microphone was found. Plug one in and try again, or join with them turned off.';
  if (failure === MediaDeviceFailure.DeviceInUse)
    return 'Another app is using your camera or microphone. Close it and try again, or join with them turned off.';
  return 'Your camera or microphone couldn’t be started. You can still join with them turned off.';
};

export const deviceProblem = (err: unknown) => failureText(MediaDeviceFailure.getFailure(err));

const networkProblem = (err: unknown) => {
  const text = String((err as any)?.message || '');
  if (/token|unauthori[sz]ed|401|403/i.test(text)) return 'Your place in this call has expired. Join again to get a new one.';
  return 'We couldn’t connect to the call. Check your internet connection and try again.';
};

export default function GetlyRoom({ defaultName, askName, getToken, onLeft }: {
  defaultName?: string;
  askName?: boolean;
  getToken: (name: string) => Promise<JoinTicket>;
  onLeft?: () => void;
}) {
  const [choices, setChoices] = useState<LocalUserChoices | null>(null);
  const [ticket, setTicket] = useState<JoinTicket | null>(null);
  const [joining, setJoining] = useState(false);
  const [problem, setProblem] = useState('');
  const [deviceNote, setDeviceNote] = useState('');
  const [ended, setEnded] = useState('');

  const join = async (values: LocalUserChoices) => {
    setProblem('');
    const name = (values.username || defaultName || '').trim();
    if (askName && !name) { setProblem('Type your name so people know who joined.'); return; }
    setJoining(true);
    try {
      const next = await getToken(name);
      setChoices(values);
      setTicket(next);
      setEnded('');
    } catch (err: any) {
      setProblem(err?.message || 'We couldn’t get you into the call. Please try again.');
    } finally {
      setJoining(false);
    }
  };

  const leave = (reason?: DisconnectReason) => {
    setTicket(null);
    if (reason === DisconnectReason.DUPLICATE_IDENTITY) setEnded('You joined this call from another tab or device, so this one was closed.');
    else if (reason === DisconnectReason.ROOM_DELETED) setEnded('The call has ended.');
    else if (reason === DisconnectReason.PARTICIPANT_REMOVED) setEnded('You were removed from the call.');
    else if (reason === DisconnectReason.CLIENT_INITIATED || reason === undefined) setEnded('You left the call.');
    else setEnded('The connection to the call was lost.');
    onLeft?.();
  };

  if (ended && !ticket) {
    return (
      <div className={s.ended} role="status">
        <h2 style={{ margin: 0 }}>{ended}</h2>
        <p className="muted" style={{ margin: 0 }}>You can join again while the meeting is on.</p>
        <button type="button" className="primary" onClick={() => setEnded('')}>Join again</button>
      </div>
    );
  }

  if (!ticket || !choices) {
    return (
      <div className={s.prejoin} data-lk-theme="default">
        <p style={{ margin: 0, textAlign: 'center' }}>Check your camera and microphone, then join.</p>
        {problem && <p className={s.notice} role="alert">{problem}</p>}
        {deviceNote && !problem && <p className={s.notice} role="status">{deviceNote}</p>}
        <PreJoin
          defaults={{ username: defaultName || '', videoEnabled: true, audioEnabled: true }}
          userLabel={askName ? 'Your name' : 'Name shown in the call'}
          joinLabel={joining ? 'Joining…' : 'Join meeting'}
          micLabel="Microphone"
          camLabel="Camera"
          persistUserChoices
          onValidate={(v) => !joining && (!askName || !!v.username?.trim())}
          onError={(err) => setDeviceNote(deviceProblem(err))}
          onSubmit={join}
        />
      </div>
    );
  }

  return (
    <div className={s.stage} data-lk-theme="default">
      <LiveKitRoom
        serverUrl={ticket.url}
        token={ticket.token}
        connect
        video={choices.videoEnabled ? { deviceId: choices.videoDeviceId || undefined } : false}
        audio={choices.audioEnabled ? { deviceId: choices.audioDeviceId || undefined } : false}
        options={{ adaptiveStream: true, dynacast: true }}
        onDisconnected={leave}
        onError={(err) => { setTicket(null); setEnded(networkProblem(err)); }}
        onMediaDeviceFailure={(failure) => setDeviceNote(failureText(failure))}
        style={{ height: '100%' }}
      >
        <VideoConference />
        <RoomAudioRenderer />
      </LiveKitRoom>
      {deviceNote && <p className={s.notice} role="status" style={{ position: 'absolute', margin: 12, maxWidth: 420 }}>{deviceNote}</p>}
    </div>
  );
}
