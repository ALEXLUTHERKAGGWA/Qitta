export const videoLimit = 16 * 1024 * 1024;
export const photoLimit = 4 * 1024 * 1024;
const maxInput = 80 * 1024 * 1024;
const maxSeconds = 20;

function mediaEvent(target: EventTarget, success: string, timeout: number) {
  return new Promise<void>((resolve, reject) => {
    const cleanup = () => {
      clearTimeout(timer);
      target.removeEventListener(success, ready);
      target.removeEventListener('error', failed);
    };
    const ready = () => {
      cleanup();
      resolve();
    };
    const failed = () => {
      cleanup();
      reject(Error('videoConvert'));
    };
    const timer = setTimeout(failed, timeout);
    target.addEventListener(success, ready, { once: true });
    target.addEventListener('error', failed, { once: true });
  });
}

/** Convert camera MOV to a short muted MP4 in the browser, without copying source metadata. */
export async function prepareListingVideo(file: File, maxBytes = videoLimit): Promise<File> {
  const mov = file.type === 'video/quicktime' || /\.mov$/i.test(file.name);
  if (!mov && file.type !== 'video/mp4' && !/\.mp4$/i.test(file.name)) throw Error('videoConvert');
  if (file.size > maxInput) throw Error('videoSize');

  const video = document.createElement('video');
  const url = URL.createObjectURL(file);
  video.muted = true;
  video.playsInline = true;
  video.preload = 'auto';
  let stream: MediaStream | undefined;
  let recorder: MediaRecorder | undefined;
  let frame = 0;
  try {
    const metadata = mediaEvent(video, 'loadedmetadata', 10_000);
    video.src = url;
    await metadata;
    if (!Number.isFinite(video.duration) || video.duration <= 0 || video.duration > maxSeconds)
      throw Error('videoDuration');
    if (!mov && file.size <= maxBytes) return new File([file], file.name, { type: 'video/mp4' });

    const canvas = document.createElement('canvas');
    const ctx = canvas.getContext('2d');
    if (
      !ctx ||
      !canvas.captureStream ||
      typeof MediaRecorder === 'undefined' ||
      !MediaRecorder.isTypeSupported('video/mp4') ||
      !video.videoWidth ||
      !video.videoHeight
    )
      throw Error('videoConvert');
    const scale = Math.min(
      1,
      720 / Math.min(video.videoWidth, video.videoHeight),
      1280 / Math.max(video.videoWidth, video.videoHeight),
    );
    canvas.width = Math.max(2, 2 * Math.round((video.videoWidth * scale) / 2));
    canvas.height = Math.max(2, 2 * Math.round((video.videoHeight * scale) / 2));
    await video.play();
    if (video.readyState < 2) await mediaEvent(video, 'loadeddata', 10_000);
    stream = canvas.captureStream(24);
    const parts: Blob[] = [];
    recorder = new MediaRecorder(stream, {
      mimeType: 'video/mp4',
      videoBitsPerSecond: Math.min(2_000_000, Math.floor((maxBytes * 6) / maxSeconds)),
    });
    recorder.addEventListener('dataavailable', (event) => parts.push(event.data));
    recorder.start();
    const stopped = mediaEvent(recorder, 'stop', 35_000);
    const paint = () => {
      ctx.drawImage(video, 0, 0, canvas.width, canvas.height);
      if (video.ended) {
        if (recorder?.state === 'recording') recorder.stop();
      } else {
        frame = requestAnimationFrame(paint);
      }
    };
    frame = requestAnimationFrame(paint);
    await stopped;
    const output = new File(parts, 'cat-video.mp4', { type: 'video/mp4' });
    if (!output.size) throw Error('videoConvert');
    if (output.size > maxBytes) throw Error('videoSize');
    return output;
  } finally {
    cancelAnimationFrame(frame);
    if (recorder?.state === 'recording') recorder.stop();
    stream?.getTracks().forEach((track) => track.stop());
    video.pause();
    video.removeAttribute('src');
    video.load();
    URL.revokeObjectURL(url);
  }
}
