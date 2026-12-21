import { useEffect, useRef, useState } from 'react';
import { estimatePortion, type PortionGeometry } from '../core/depth';

/**
 * Portion sizing with the depth sensing that Chrome on ARCore Android phones
 * offers through WebXR (the "depth-sensing" and "camera-access" features).
 * It plays the part LiDAR plays on iPhone: the depth map goes through the
 * same estimator, and Claude gets the same measurements.
 *
 * Not yet run on a phone: written against the WebXR Depth Sensing and Raw
 * Camera Access specs only.
 */

/** WebXR Raw Camera Access, which @types/webxr does not cover yet. */
interface XRCamera {
  readonly width: number;
  readonly height: number;
}
type CameraBinding = XRWebGLBinding & { getCameraImage(camera: XRCamera): WebGLTexture };

let support: Promise<boolean> | undefined;

/** Whether this browser can start an AR session at all. Depth itself is only known once one starts. */
export function useDepthSupport(): boolean {
  const [supported, setSupported] = useState(false);
  useEffect(() => {
    support ??= navigator.xr?.isSessionSupported('immersive-ar').catch(() => false) ?? Promise.resolve(false);
    void support.then(setSupported);
  }, []);
  return supported;
}

const DEPTH_WIDTH = 160;

/** Samples the CPU depth map on a grid over the view, with intrinsics from the projection matrix. */
function depthFrame(depth: XRCPUDepthInformation, view: XRView, aspect: number) {
  const width = DEPTH_WIDTH;
  const height = Math.max(9, Math.round(DEPTH_WIDTH / aspect));
  const depths = new Float32Array(width * height);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      let d = 0;
      try {
        d = depth.getDepthInMeters((x + 0.5) / width, (y + 0.5) / height);
      } catch {
        d = 0;
      }
      depths[y * width + x] = d;
    }
  }
  // Column-major projection: fx = P0·W/2, cx = (1 − P8)·W/2, fy = P5·H/2, cy = (1 + P9)·H/2 with y pointing down.
  const p = view.projectionMatrix;
  return {
    width,
    height,
    depths,
    fx: (p[0] * width) / 2,
    fy: (p[5] * height) / 2,
    cx: ((1 - p[8]) * width) / 2,
    cy: ((1 + p[9]) * height) / 2,
  };
}

/** Copies the camera texture into a JPEG. WebGL rows come bottom-up, so they are flipped. */
function cameraJpeg(gl: WebGL2RenderingContext, texture: WebGLTexture, width: number, height: number): string {
  const fb = gl.createFramebuffer();
  gl.bindFramebuffer(gl.FRAMEBUFFER, fb);
  gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0);
  const pixels = new Uint8ClampedArray(width * height * 4);
  gl.readPixels(0, 0, width, height, gl.RGBA, gl.UNSIGNED_BYTE, pixels);
  gl.bindFramebuffer(gl.FRAMEBUFFER, null);
  gl.deleteFramebuffer(fb);
  const flipped = new Uint8ClampedArray(pixels.length);
  const row = width * 4;
  for (let y = 0; y < height; y++) flipped.set(pixels.subarray((height - 1 - y) * row, (height - y) * row), y * row);
  const canvas = document.createElement('canvas');
  canvas.width = width;
  canvas.height = height;
  canvas.getContext('2d')!.putImageData(new ImageData(flipped, width, height), 0, 0);
  return canvas.toDataURL('image/jpeg', 0.9);
}

export function DepthCapture({ onCapture, onCancel }: { onCapture: (image: string, geometry?: PortionGeometry) => void; onCancel: () => void }) {
  const overlay = useRef<HTMLDivElement>(null);
  const shoot = useRef(false);
  const [status, setStatus] = useState('Starting the AR camera…');
  const [error, setError] = useState<string>();
  const [session, setSession] = useState<XRSession>();
  // The session lives for the whole capture; the latest callbacks are read through refs.
  const callbacks = useRef({ onCapture, onCancel });
  callbacks.current = { onCapture, onCancel };

  useEffect(() => {
    let active: XRSession | undefined;
    let done = false;
    (async () => {
      try {
        const xr = navigator.xr;
        if (!xr) throw new Error('This browser has no WebXR.');
        const s = await xr.requestSession('immersive-ar', {
          requiredFeatures: ['depth-sensing', 'camera-access'],
          optionalFeatures: ['dom-overlay'],
          domOverlay: overlay.current ? { root: overlay.current } : undefined,
          depthSensing: { usagePreference: ['cpu-optimized'], dataFormatPreference: ['float32', 'luminance-alpha'] },
        } as XRSessionInit);
        active = s;
        setSession(s);
        s.addEventListener('end', () => {
          if (!done) callbacks.current.onCancel();
        });
        const canvas = document.createElement('canvas');
        const gl = canvas.getContext('webgl2', { xrCompatible: true }) as WebGL2RenderingContext | null;
        if (!gl) throw new Error('WebGL 2 is not available.');
        await s.updateRenderState({ baseLayer: new XRWebGLLayer(s, gl) });
        const space = await s.requestReferenceSpace('viewer');
        const binding = new XRWebGLBinding(s, gl) as CameraBinding;
        setStatus('Hold the phone over the plate, then tap the shutter.');
        const onFrame = (_: number, frame: XRFrame) => {
          if (done) return;
          const pose = frame.getViewerPose(space);
          const layer = s.renderState.baseLayer;
          if (layer) gl.bindFramebuffer(gl.FRAMEBUFFER, layer.framebuffer);
          const view = pose?.views[0];
          if (shoot.current && view) {
            shoot.current = false;
            const camera = (view as XRView & { camera?: XRCamera }).camera;
            const depth = frame.getDepthInformation(view);
            if (!camera) {
              setError('This phone did not give camera access to the page.');
            } else {
              const texture = binding.getCameraImage(camera);
              const image = cameraJpeg(gl, texture, camera.width, camera.height);
              const geometry = depth ? estimatePortion(depthFrame(depth, view, camera.width / camera.height)) : undefined;
              done = true;
              void s.end();
              // No usable depth (too close, too dark, no flat table): the photo is still analysed, from visual cues.
              callbacks.current.onCapture(image, geometry ? { ...geometry, source: 'webxr' } : undefined);
              return;
            }
          }
          s.requestAnimationFrame(onFrame);
        };
        s.requestAnimationFrame(onFrame);
      } catch (e) {
        setError(
          `Depth capture isn't available here: ${e instanceof Error ? e.message : String(e)} ` +
            'It needs Chrome on an Android phone with ARCore depth. Use Take Photo with a scale reference instead.',
        );
      }
    })();
    return () => {
      done = true;
      void active?.end().catch(() => {});
    };
  }, []);

  return (
    <div className="camera depth" ref={overlay} role="dialog" aria-label="Depth camera">
      <div className="reticle" aria-hidden />
      <p className="camera-status">{error ?? status}</p>
      <div className="camera-bar">
        <button className="bar-button light" onClick={() => (session ? void session.end() : onCancel())}>Cancel</button>
        <button className="shutter" aria-label="Take photo with depth" disabled={!session || !!error} onClick={() => (shoot.current = true)} />
        <span className="bar-button" />
      </div>
    </div>
  );
}
