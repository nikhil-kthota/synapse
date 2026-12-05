import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

// The tunnel build (`--mode tunnel`) is served by `vite preview`, which forwards API calls to the
// local backend so the UI and API share one public origin (see tunnel.ps1).
const backend = {
  target: 'http://localhost:8080',
  changeOrigin: true,
  configure: (proxy) => {
    // Same-origin through the proxy: drop Origin so Spring doesn't treat it as a CORS request
    // from an unknown (and changing) trycloudflare.com host.
    proxy.on('proxyReq', (proxyReq) => proxyReq.removeHeader('origin'))
  },
}

// https://vite.dev/config/
export default defineConfig({
  plugins: [react()],
  base: '/synapse/',
  preview: {
    port: 4173,
    strictPort: true,
    allowedHosts: ['.trycloudflare.com'],
    proxy: {
      '/api': backend,
      '/actuator/health': backend,
    },
  },
})
