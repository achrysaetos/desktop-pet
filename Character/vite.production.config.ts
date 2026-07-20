import { defineConfig } from "vite";
import { copyFile, mkdir, readFile } from "node:fs/promises";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { classicFileEntryPlugin } from "./vite.file-entry.ts";

const characterDirectory = dirname(fileURLToPath(import.meta.url));
const productionMotionAssets = (await readFile(
  join(characterDirectory, "production-motion-assets.txt"),
  "utf8",
)).trim().split("\n");
const productionAssets = [
  "models/female.vrm",
  "models/male.vrm",
  ...productionMotionAssets,
];

function exactProductionAssetsPlugin() {
  return {
    name: "desktop-pet-exact-production-assets",
    async writeBundle(options: { dir?: string }) {
      const outputDirectory = resolve(
        characterDirectory,
        options.dir ?? "dist-production",
      );
      for (const relativePath of productionAssets) {
        const destination = join(outputDirectory, relativePath);
        await mkdir(dirname(destination), { recursive: true });
        await copyFile(
          join(characterDirectory, "public", relativePath),
          destination,
        );
      }
    },
  };
}

export default defineConfig({
  base: "./",
  publicDir: false,
  plugins: [classicFileEntryPlugin, exactProductionAssetsPlugin()],
  build: {
    assetsInlineLimit: 0,
    chunkSizeWarningLimit: 1_000,
    copyPublicDir: false,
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
