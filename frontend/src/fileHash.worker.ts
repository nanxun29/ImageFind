import { Sha256 } from "./sha256";
self.onmessage = async (event: MessageEvent<File>) => {
  try {
    const file = event.data;
    const hash = new Sha256();
    for (let offset = 0; offset < file.size; offset += 4 * 1024**2) {
      const data = await file.slice(offset, offset + 4 * 1024**2).arrayBuffer();
      hash.update(new Uint8Array(data));
      self.postMessage({ progress: Math.min(1, (offset + data.byteLength) / file.size) });
    }
    self.postMessage({ digest: hash.digest() });
  } catch (error) {
    self.postMessage({ error: (error as Error).message, name: (error as Error).name });
  }
};
