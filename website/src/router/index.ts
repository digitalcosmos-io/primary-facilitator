import { defineRouter } from '#q-app';
import { createRouter, createWebHistory } from 'vue-router';
import routes from './routes';

export default defineRouter(function () {
  return createRouter({
    // Restore the saved position on back/forward; top of the page otherwise.
    scrollBehavior: (_to, _from, savedPosition) => savedPosition || { left: 0, top: 0 },
    routes,
    // `import.meta.env.QUASAR_*`, not `process.env.*`: there is no `process`
    // shim in client code.
    history: createWebHistory(import.meta.env.QUASAR_VUE_ROUTER_BASE),
  });
});
