import type { RouteRecordRaw } from 'vue-router';

const routes: RouteRecordRaw[] = [
  {
    path: '/',
    component: () => import('@/layouts/MainLayout.vue'),
    children: [
      { path: '', name: 'home', component: () => import('@/pages/HomePage.vue') },
      { path: 'how-it-works', name: 'how', component: () => import('@/pages/HowItWorksPage.vue') },
      { path: 'pipelines', name: 'pipelines', component: () => import('@/pages/PipelinesPage.vue') },
      { path: 'get-started', name: 'start', component: () => import('@/pages/GetStartedPage.vue') },
      { path: 'status', name: 'status', component: () => import('@/pages/StatusPage.vue') },
    ],
  },

  // Always leave this as the last one.
  {
    path: '/:catchAll(.*)*',
    component: () => import('@/pages/ErrorNotFound.vue'),
  },
];

export default routes;
