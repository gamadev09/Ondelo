import { defineConfig, type Plugin } from 'vite';
import preact from '@preact/preset-vite';

/**
 * Tizen 5.5 WebView loads apps from file:// and blocks <script type="module">
 * due to file:// CORS restrictions. Convert the built entry tag into a classic
 * deferred script so it executes cleanly on Samsung TVs.
 */
function tizenClassicScriptPlugin(): Plugin {
  return {
    name: 'tizen-classic-script',
    enforce: 'post',
    transformIndexHtml(html) {
      return html
        .replace(/<script type="module" crossorigin src="([^"]+)"><\/script>/g, '<script defer src="$1"></script>')
        .replace(/\s+crossorigin(?=>|\s)/g, '');
    },
  };
}

export default defineConfig({
  plugins: [preact(), tizenClassicScriptPlugin()],
  base: './',
  server: {
    proxy: {
      '/ytm': {
        target: 'https://music.youtube.com',
        changeOrigin: true,
        rewrite: (p) => p.replace(/^\/ytm/, '/youtubei/v1'),
      },
      '/yt-player': {
        target: 'https://www.youtube.com',
        changeOrigin: true,
        rewrite: () => '/youtubei/v1/player?prettyPrint=false',
      },
    },
  },
  build: {
    outDir: 'dist',
    target: 'es2017',
    minify: 'esbuild',
    rollupOptions: {
      output: {
        format: 'iife',
        inlineDynamicImports: true,
      },
    },
  },
});
