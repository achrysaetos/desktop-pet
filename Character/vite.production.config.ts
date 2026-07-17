import { defineConfig } from "vite";

export default defineConfig({
  base: "./",
  build: {
    assetsInlineLimit: 0,
    chunkSizeWarningLimit: 1_000,
    copyPublicDir: true,
    emptyOutDir: true,
    outDir: "dist-production",
    sourcemap: false,
    target: "es2022",
    rolldownOptions: {
      input: "production.html",
      output: {
        assetFileNames: "assets/[name]-[hash][extname]",
        chunkFileNames: "assets/[name]-[hash].js",
        entryFileNames: "assets/character-[hash].js",
      },
    },
  },
});
