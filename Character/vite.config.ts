import { defineConfig, type UserConfig } from "vite";

export const CHARACTER_VITE_CONFIG = {
  base: "./",
  build: {
    sourcemap: false,
  },
} satisfies UserConfig;

export default defineConfig(CHARACTER_VITE_CONFIG);
