import { defineConfig, type Plugin, type UserConfig } from "vite";

export function classicFileEntry(html: string): string {
  const transformed = html.replace(
    /<script type="module"(?: crossorigin)? src=("[^"\n]+")><\/script>/,
    '<script defer src=$1></script>',
  );
  if (transformed === html) {
    throw new Error("Vite did not emit the expected single module entry");
  }
  return transformed.replace(
    /(<link rel="stylesheet") crossorigin( href="\.\/[^"\n]+">)/g,
    "$1$2",
  );
}

const classicFileEntryPlugin: Plugin = {
  name: "desktop-pet-classic-file-entry",
  apply: "build",
  transformIndexHtml: {
    order: "post",
    handler: classicFileEntry,
  },
};

export const CHARACTER_VITE_CONFIG = {
  base: "./",
  plugins: [classicFileEntryPlugin],
  build: {
    sourcemap: false,
  },
} satisfies UserConfig;

export default defineConfig(CHARACTER_VITE_CONFIG);
