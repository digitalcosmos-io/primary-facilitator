<template>
  <q-page>
    <!-- Hero -->
    <section class="dc-aurora hero">
      <div class="dc-shell hero__inner">
        <span class="dc-pill hero__badge">
          <span class="dc-dot" aria-hidden="true"></span>
          Open source · runs on machines you own
        </span>

        <h1 class="dc-display hero__title">
          Your lab's machines, as
          <span class="dc-gradient-text">one test cluster</span>
        </h1>

        <p class="dc-lead hero__subtitle">
          AI agents write code faster than one machine can verify it.
        </p>
        <p class="dc-body dc-measure hero__description">
          Primary Facilitator turns the computers you already have into a k3s cluster and offers
          their processors and memory to your project's own agentic workflow. Tests run there, side
          by side, while the agents keep working here.
        </p>

        <div class="dc-cta-row hero__actions">
          <q-btn
            unelevated
            no-caps
            class="dc-btn dc-btn--primary"
            to="/get-started"
            label="Get started"
            :icon-right="matArrowForward"
          />
          <q-btn
            flat
            no-caps
            class="dc-btn dc-btn--ghost"
            to="/how-it-works"
            label="How it works"
          />
        </div>

        <div class="dc-pill-row hero__pills">
          <span v-for="pill in pills" :key="pill" class="dc-pill">{{ pill }}</span>
        </div>
      </div>
    </section>

    <!-- The problem -->
    <section class="dc-section dc-section--alt">
      <div class="dc-shell">
        <header class="dc-reveal dc-section-head">
          <span class="dc-eyebrow">The bottleneck</span>
          <h2 class="dc-h2">Verification, not writing, is what a queue of changes waits for</h2>
          <p class="dc-body dc-measure dc-mt-md">
            A project built on one development machine tests on that machine. Several agents can
            write at once; their changes then wait in line for the one place that can judge them,
            and the longer they wait the more they conflict.
          </p>
        </header>

        <div class="dc-bento dc-mt-xl">
          <article v-for="item in problems" :key="item.title" class="dc-card dc-reveal">
            <span class="dc-chip-icon"><q-icon :name="item.icon" size="24px" /></span>
            <h3 class="dc-h3">{{ item.title }}</h3>
            <p class="dc-small">{{ item.text }}</p>
          </article>
        </div>
      </div>
    </section>

    <hr class="dc-seam" />

    <!-- What it is -->
    <section class="dc-section">
      <div class="dc-shell">
        <div class="dc-split dc-split--wide-start dc-split--center">
          <div class="dc-reveal">
            <span class="dc-eyebrow">What it is</span>
            <h2 class="dc-h2">It provides resources. Your project orchestrates.</h2>
            <p class="dc-body dc-mt-md">
              One machine is the primary: you sit at it, the agents work on it, and it runs the
              cluster's control plane. The lab machines only verify.
            </p>
            <p class="dc-body dc-mt-md">
              What a ticket is, how work is claimed and when to verify stay your project's own. The
              facilitator answers two questions, what is free and can this stage run there, and then
              runs it.
            </p>
            <div class="dc-cta-row dc-mt-lg">
              <q-btn
                flat
                no-caps
                class="dc-btn dc-btn--ghost"
                to="/how-it-works"
                label="The model in detail"
                :icon-right="matArrowForward"
              />
            </div>
          </div>

          <div class="dc-reveal">
            <pre class="dc-code" aria-label="Example: asking what is free"><span class="dc-code__mute">$</span> primary-facilitator capacity
NODE              FREE_CPU   FREE_MEM
lab-host-a             7.0     13.0Gi
lab-host-b             3.5      6.1Gi
lab-host-c             7.0      6.2Gi

unit          size default   1 CPU / 1Gi
integration   size large     6 CPU / 10Gi

<span class="dc-code__mute">$</span> primary-facilitator run unit
[unit-3f9a2c1-e1483a] on lab-host-a
[unit-3f9a2c1-e1483a] PASSED in 8s</pre>
            <p class="dc-small dc-mt-sm">
              Illustrative output with placeholder machine names.
            </p>
          </div>
        </div>
      </div>
    </section>

    <!-- What you get -->
    <section class="dc-section dc-section--alt">
      <div class="dc-shell">
        <header class="dc-reveal dc-section-head">
          <span class="dc-eyebrow">What you get</span>
          <h2 class="dc-h2">From a list of addresses to verdicts you can trust</h2>
        </header>

        <div class="dc-bento dc-mt-xl">
          <article v-for="item in features" :key="item.title" class="dc-card dc-reveal">
            <span class="dc-chip-icon"><q-icon :name="item.icon" size="24px" /></span>
            <h3 class="dc-h3">{{ item.title }}</h3>
            <p class="dc-small">{{ item.text }}</p>
          </article>
        </div>
      </div>
    </section>

    <!-- Closing CTA -->
    <section class="dc-section dc-aurora">
      <div class="dc-shell text-center">
        <div class="dc-reveal dc-cta-block">
          <h2 class="dc-h2">A stack too large for one machine?</h2>
          <p class="dc-body dc-measure-tight dc-mx-auto dc-mt-md">
            A pipeline divides a project's test stack among the machines, service by service, in a
            dialog with you: every lab is different.
          </p>
          <div class="dc-cta-row justify-center dc-mt-lg">
            <q-btn
              unelevated
              no-caps
              class="dc-btn dc-btn--primary"
              to="/pipelines"
              label="See pipelines"
              :icon-right="matArrowForward"
            />
          </div>
        </div>
      </div>
    </section>
  </q-page>
</template>

<script setup lang="ts">
import {
  matArrowForward,
  matLock,
  matLaptop,
  matDevicesOther,
  matLan,
  matStraighten,
  matCommit,
  matGavel,
  matPreview,
  matShield,
} from '@quasar/extras/material-icons';
import { usePageMeta } from '@/composables/usePageMeta';
import { useReveal } from '@/composables/useReveal';

usePageMeta(
  '/',
  "Primary Facilitator turns the machines you already own into a k3s cluster and offers their processors and memory to your project's agentic workflow.",
);
useReveal();

const pills = ['k3s', 'One command on PATH', 'Unpushed commits', 'Falls back to local runs'];

const problems = [
  {
    icon: matLock,
    title: 'One stack, one run at a time',
    text: 'Every branch tests against the single local stack, so a lock lets one run through while the other cores sit idle.',
  },
  {
    icon: matLaptop,
    title: 'Limits sized for a laptop',
    text: 'Container limits and test worker counts are fixed numbers. A bigger machine does not make the suite faster until those numbers can move.',
  },
  {
    icon: matDevicesOther,
    title: 'Idle hardware beside it',
    text: 'The lab machines are there, each a separate hand-built host that knows nothing about the others.',
  },
];

const features = [
  {
    icon: matLan,
    title: 'A cluster from a list of addresses',
    text: "Give each machine's address and a sudo user. One password prompt becomes key-based access; k3s is installed and joined for you.",
  },
  {
    icon: matStraighten,
    title: 'Runs sized by what is free',
    text: 'A stage declares the sizes it can run at. A run gets the largest that fits right now and is told what it got.',
  },
  {
    icon: matCommit,
    title: 'Unpushed commits, no token',
    text: 'Jobs fetch the commit from the primary through a read-only service only pods can reach. Nothing has to be pushed to be tested.',
  },
  {
    icon: matGavel,
    title: 'Honest verdicts',
    text: 'A commit that could not be fetched, a run out of memory, a missing image: reported as infrastructure, never as a failing test.',
  },
  {
    icon: matPreview,
    title: 'A plan before every change',
    text: 'Every command prints what it would run, and where, with DRY_RUN=1. Secrets are never part of that output.',
  },
  {
    icon: matShield,
    title: 'Touches only its own',
    text: 'Lab machines run other things. What the tool writes is marked; a cluster or a setting it did not write is refused, not overwritten.',
  },
];
</script>

<style lang="scss" scoped>
.hero {
  padding-block: clamp(76px, 12vw, 168px);
}

.hero__inner {
  display: flex;
  flex-direction: column;
  align-items: flex-start;
}

.hero__badge {
  margin-bottom: 26px;
}

.hero__title {
  max-width: 16ch;
}

.hero__subtitle {
  margin-top: 22px;
  font-weight: 500;
  color: var(--dc-ink);
}

.hero__description {
  margin-top: 16px;
}

.hero__actions {
  margin-top: 34px;
}

.hero__pills {
  margin-top: 40px;
  padding-top: 28px;
  border-top: 1px solid var(--dc-line);
  width: 100%;
}
</style>
