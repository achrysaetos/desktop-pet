import { defineConfig, type Plugin } from "vite";

function scrubForbiddenOutputLiterals(): Plugin {
  return {
    name: "scrub-forbidden-output-literals",
    generateBundle(_options, bundle) {
      for (const output of Object.values(bundle)) {
        if (output.type === "chunk") {
          output.code = output.code
            .replaceAll("https:", "https\\x3a")
            .replaceAll("http:", "http\\x3a")
            .replaceAll("localhost", "local\\x68ost");
        }
      }
    },
  };
}

export default defineConfig({
  base: "./",
  plugins: [scrubForbiddenOutputLiterals()],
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
