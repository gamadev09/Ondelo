import { defineConfig, type Plugin } from 'vite';
import preact from '@preact/preset-vite';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const here = path.dirname(fileURLToPath(import.meta.url));
/** The Samsung app's source, which this build shares. */
const shared = path.resolve(here, '../ondelo-tizen/src');
const lgPlatform = path.resolve(here, 'src/platform.ts');

/** The shared code's `platform` module is Samsung's; here it's LG's. */
function webosPlatform(): Plugin {
  return {
    name: 'webos-platform',
    enforce: 'pre',
    resolveId(source, importer) {
      if (!importer || !/(^|\/)platform$/.test(source)) return null;
      const from = path.resolve(path.dirname(importer.split('?')[0]), source);
      return from === path.join(shared, 'platform') ? lgPlatform : null;
    },
  };
}

/**
 * webOS, like Tizen, loads apps from file://, where <script type="module"> is refused: make the
 * built entry a classic deferred script.
 */
function classicScript(): Plugin {
  return {
    name: 'classic-script',
    enforce: 'post',
    transformIndexHtml(html) {
      return html
        .replace(/<script type="module" crossorigin src="([^"]+)"><\/script>/g, '<script defer src="$1"></script>')
        .replace(/\s+crossorigin(?=>|\s)/g, '');
    },
  };
}

export default defineConfig({
  plugins: [webosPlatform(), preact(), classicScript()],
  base: './',
  // One Preact for both folders' code.
  resolve: { dedupe: ['preact'] },
  server: { fs: { allow: [here, shared] } },
  build: {
    outDir: 'dist',
    // webOS 5 (2020) runs Chrome 68, the same age as a Tizen 5.5 TV.
    target: 'es2017',
    minify: 'esbuild',
    rollupOptions: { output: { format: 'iife', inlineDynamicImports: true } },
  },
});
