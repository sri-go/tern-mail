import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";
import tailwindcss from "@tailwindcss/vite";

export default defineConfig({
  root: "src/web",
  publicDir: "../../public",
  plugins: [react(), tailwindcss()],
  build: { outDir: "../../dist/client", emptyOutDir: true },
  // Preact's React layer keeps the phone download small; tests still run against React.
  resolve: {
    alias: {
      react: "preact/compat",
      "react-dom/client": "preact/compat/client",
      "react-dom": "preact/compat",
      "react/jsx-runtime": "preact/jsx-runtime",
      "react/jsx-dev-runtime": "preact/jsx-dev-runtime",
    },
  },
  server: {
    port: 5173,
    // Keys are path prefixes, so "/api" alone would also catch the web app's own /api.ts module.
    proxy: {
      "/api/": "http://127.0.0.1:8787",
      "/auth/": "http://127.0.0.1:8787",
      "^/mcp(\\?|$)": "http://127.0.0.1:8787",
    },
  },
});
