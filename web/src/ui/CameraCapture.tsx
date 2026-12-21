import { useEffect, useRef, useState } from 'react';

/** Opens the back camera when the browser allows it, for a still photo. */
export function useCameraStream(video: React.RefObject<HTMLVideoElement | null>, enabled = true) {
  const [error, setError] = useState<string>();
  const [ready, setReady] = useState(false);
  useEffect(() => {
    if (!enabled) return;
    let stream: MediaStream | undefined;
    let stopped = false;
    if (!navigator.mediaDevices?.getUserMedia) {
      setError('This browser cannot open the camera. Choose a photo instead.');
      return;
    }
    navigator.mediaDevices
      .getUserMedia({ video: { facingMode: { ideal: 'environment' }, width: { ideal: 1920 }, height: { ideal: 1440 } }, audio: false })
      .then(async (s) => {
        if (stopped) return s.getTracks().forEach((t) => t.stop());
        stream = s;
        if (video.current) {
          video.current.srcObject = s;
          await video.current.play().catch(() => {});
          setReady(true);
        }
      })
      .catch((e: Error) => setError(e.name === 'NotAllowedError' ? 'Camera access was refused. Allow it in the browser, or choose a photo instead.' : `The camera could not be opened. ${e.message}`));
    return () => {
      stopped = true;
      stream?.getTracks().forEach((t) => t.stop());
    };
  }, [video, enabled]);
  return { error, ready };
}

/** The current video frame as a canvas. */
export function grabFrame(video: HTMLVideoElement): HTMLCanvasElement {
  const canvas = document.createElement('canvas');
  canvas.width = video.videoWidth;
  canvas.height = video.videoHeight;
  canvas.getContext('2d')!.drawImage(video, 0, 0);
  return canvas;
}

export function CameraCapture({ onCapture, onCancel, onLibrary }: { onCapture: (dataUrl: string) => void; onCancel: () => void; onLibrary?: () => void }) {
  const video = useRef<HTMLVideoElement>(null);
  const { error, ready } = useCameraStream(video);
  return (
    <div className="camera" role="dialog" aria-label="Camera">
      <video ref={video} playsInline muted />
      {error && <p className="camera-error">{error}</p>}
      <div className="camera-bar">
        <button className="bar-button light" onClick={onCancel}>Cancel</button>
        <button
          className="shutter"
          aria-label="Take photo"
          disabled={!ready}
          onClick={() => video.current && onCapture(grabFrame(video.current).toDataURL('image/jpeg', 0.9))}
        />
        {onLibrary ? <button className="bar-button light" onClick={onLibrary}>Library</button> : <span className="bar-button" />}
      </div>
    </div>
  );
}
