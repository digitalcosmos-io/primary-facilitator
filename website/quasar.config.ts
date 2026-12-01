// Configuration of the site.
// https://v2.quasar.dev/quasar-cli-vite/quasar-config-file

import { defineConfig } from '#q-app';

export default defineConfig(() => {
  return {
    boot: [],

    css: ['app.scss'],

    // No 'material-icons' webfont: icons are tree-shaken SVG imports
    // (@quasar/extras/material-icons) with iconSet 'svg-material-icons' below.
    extras: ['roboto-font'],

    build: {
      target: {
        browser: ['es2022', 'firefox115', 'chrome115', 'safari14'],
        node: 'node20',
      },

      typescript: {
        strict: true,
        vueShim: true,
      },

      // Real paths (/how-it-works), so the host must answer every unknown path
      // with index.html; firebase.json carries that rewrite.
      vueRouterMode: 'history',

      vitePlugins: [
        [
          'vite-plugin-checker',
          {
            vueTsc: true,
            eslint: {
              lintCommand: 'eslint -c ./eslint.config.js "./src*/**/*.{ts,js,mjs,cjs,vue}"',
              useFlatConfig: true,
            },
          },
          { server: false },
        ],
      ],
    },

    devServer: {
      open: false,
    },

    framework: {
      config: {
        dark: 'auto',
      },
      iconSet: 'svg-material-icons',
      // Meta sets each page's title and description.
      plugins: ['Meta'],
    },

    animations: [],
  };
});
