import { defineConfig } from "vite";

export default defineConfig({
  base: "./",
  publicDir: false,
  build: {
    assetsInlineLimit: 0,
    chunkSizeWarningLimit: 1_000,
    copyPublicDir: false,
    emptyOutDir: true,
    outDir: "Embedded",
    sourcemap: false,
    target: "es2022",
    rolldownOptions: {
      input: "production.html",
      output: {
        assetFileNames: "assets/[name][extname]",
        chunkFileNames: "assets/[name].js",
        entryFileNames: "assets/character.js",
      },
    },
  },
});
