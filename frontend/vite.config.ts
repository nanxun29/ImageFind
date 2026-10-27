import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";

export default defineConfig({
  base: "./",
  plugins: [react()],
  build: {
    rollupOptions: {
      input: { main: 'index.html', 'direct-media-worker': 'src/directMedia.worker.ts' },
      output: { entryFileNames: chunk => chunk.name === 'direct-media-worker' ? 'direct-media-worker.js' : 'assets/[name]-[hash].js' },
    },
  },
  server: {
    port: 5173,
    headers: { "Service-Worker-Allowed": "/" },
    proxy: { "/api": "http://127.0.0.1:8765" }
  }
});
