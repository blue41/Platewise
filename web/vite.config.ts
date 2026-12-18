import { defineConfig } from 'vitest/config';
import react from '@vitejs/plugin-react';

/**
 * The web app calls the Platewise server at /api on its own origin. In
 * development Vite passes those calls to the server on this machine, so the
 * browser never needs CORS or a key. PLATEWISE_API overrides the address.
 */
const api = process.env.PLATEWISE_API ?? 'http://127.0.0.1:8787';

// `base: './'` lets the built site run from any folder.
export default defineConfig({
  base: './',
  plugins: [react()],
  server: { proxy: { '/api': { target: api, changeOrigin: false } } },
  preview: { proxy: { '/api': { target: api, changeOrigin: false } } },
  test: { environment: 'node' },
});
