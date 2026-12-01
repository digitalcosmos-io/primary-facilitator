<template>
  <!-- Standalone full-screen card: the catch-all route mounts this WITHOUT the
       main layout, so it must not use <q-page>. -->
  <main class="not-found dc-aurora flex flex-center">
    <div class="dc-shell text-center">
      <p class="not-found__code dc-gradient-text">404</p>
      <h1 class="dc-h2 dc-mt-md">This page does not exist</h1>
      <p class="dc-body dc-measure-tight dc-mx-auto dc-mt-md">
        The address may be mistyped, or the page has moved.
      </p>
      <div class="dc-cta-row justify-center dc-mt-lg">
        <q-btn
          unelevated
          no-caps
          class="dc-btn dc-btn--primary"
          to="/"
          label="Back to the overview"
          :icon-right="matArrowForward"
        />
      </div>
    </div>
  </main>
</template>

<script setup lang="ts">
import { useMeta } from 'quasar';
import { matArrowForward } from '@quasar/extras/material-icons';

// This page must never be indexed.
useMeta({
  title: 'Page not found — Primary Facilitator',
  meta: { robots: { name: 'robots', content: 'noindex,follow' } },
});
</script>

<style lang="scss" scoped>
.not-found {
  min-height: 100vh;
}

.not-found__code {
  margin: 0;
  font-size: clamp(4rem, 14vw, 9rem);
  font-weight: 700;
  line-height: 1;
  letter-spacing: -0.04em;
}
</style>
