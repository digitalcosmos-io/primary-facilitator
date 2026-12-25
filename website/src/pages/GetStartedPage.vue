<template>
  <q-page>
    <section class="dc-aurora dc-page-head">
      <div class="dc-shell">
        <span class="dc-eyebrow">Get started</span>
        <h1 class="dc-display dc-page-head__title">From nothing to a first run</h1>
        <p class="dc-lead dc-measure dc-mt-md">
          Everything is a <span class="dc-inline-code">make</span> command run on the primary. Add
          <span class="dc-inline-code">DRY_RUN=1</span> to any of them to see what it would do, and
          where, before it does anything.
        </p>
      </div>
    </section>

    <section class="dc-section dc-section--alt">
      <div class="dc-shell">
        <header class="dc-reveal dc-section-head">
          <span class="dc-eyebrow">What you need</span>
          <h2 class="dc-h2">Machines you already have</h2>
        </header>

        <div class="dc-bento dc-mt-xl">
          <article v-for="item in needs" :key="item.title" class="dc-card dc-reveal">
            <h3 class="dc-h3">{{ item.title }}</h3>
            <p class="dc-small">{{ item.text }}</p>
          </article>
        </div>
      </div>
    </section>

    <hr class="dc-seam" />

    <section class="dc-section">
      <div class="dc-shell">
        <div class="dc-split dc-split--wide-end dc-split--sticky">
          <div class="dc-reveal">
            <span class="dc-eyebrow">1 · The cluster</span>
            <h2 class="dc-h2">Record, enrol, join</h2>
            <p class="dc-body dc-mt-md">
              One password prompt per machine turns into key-based access. Join the smallest machine
              first and check that whatever else runs on it still works, then join the rest.
            </p>
            <p class="dc-small dc-mt-md">
              The sudo rule in the second step gives the enrolment user passwordless sudo on that
              machine. It is what lets k3s be installed unattended, and it is opt-in.
            </p>
          </div>

          <pre class="dc-code dc-reveal" aria-label="Commands that form the cluster">make primary-init
make primary-check

make node-add NAME=lab-host-a ADDR=192.0.2.11 SSH_USER=agent
make node-enroll SUDO_RULE=1
make node-check

make cluster-init                    <span class="dc-code__mute"># asks for sudo on the primary</span>
make cluster-join NODE=lab-host-a    <span class="dc-code__mute"># the smallest machine first</span>
make cluster-status
make cluster-join
make cluster-registry

make primary-install-cli             <span class="dc-code__mute"># primary-facilitator on PATH</span></pre>
        </div>
      </div>
    </section>

    <section class="dc-section dc-section--alt">
      <div class="dc-shell">
        <div class="dc-split dc-split--wide-end dc-split--sticky">
          <div class="dc-reveal">
            <span class="dc-eyebrow">2 · A project</span>
            <h2 class="dc-h2">Describe its stages, then run one</h2>
            <p class="dc-body dc-mt-md">
              A project is a git repository whose verification can be run as commands in a fresh
              clone. One command writes a manifest into it; describe its stages there and commit.
              The image its jobs run in and its namespace are prepared at the first run.
            </p>
            <p class="dc-body dc-mt-md">
              From then on the project's own workflow uses one command, from any of its worktrees.
            </p>
          </div>

          <pre class="dc-code dc-reveal" aria-label="Commands that describe a project and run a stage">make primary-install-cli             <span class="dc-code__mute"># puts the command on PATH</span>

<span class="dc-code__mute"># in the project's directory</span>
primary-facilitator project init     <span class="dc-code__mute"># writes .primary-facilitator/project.conf: describe your stages, commit</span>
primary-facilitator discover         <span class="dc-code__mute"># can it be used, and if not why</span>
primary-facilitator capacity         <span class="dc-code__mute"># what each stage would get</span>
primary-facilitator run unit
primary-facilitator run --changed    <span class="dc-code__mute"># only the stages this commit needs</span>
primary-facilitator run unit --fresh <span class="dc-code__mute"># again, although it passed for this commit</span>
primary-facilitator project kit      <span class="dc-code__mute"># put the helper into the project, or update it</span>
primary-facilitator project audit    <span class="dc-code__mute"># what still keeps its work off the cluster</span>
primary-facilitator benchmark        <span class="dc-code__mute"># what runs reserved against what they used</span>
primary-facilitator queue            <span class="dc-code__mute"># why a run waits, and until when</span>
primary-facilitator stack up         <span class="dc-code__mute"># a stack to work against, if the project declares one</span></pre>
        </div>
      </div>
    </section>

    <section class="dc-section">
      <div class="dc-shell">
        <div class="dc-split dc-split--wide-end dc-split--sticky">
          <div class="dc-reveal">
            <span class="dc-eyebrow">3 · Day to day</span>
            <h2 class="dc-h2">Power, growth, and a stack that needs it all</h2>
            <p class="dc-body dc-mt-md">
              The lab can be switched off when nobody is working and brought back without losing
              the cluster. Machines are added and removed one at a time.
            </p>
            <div class="dc-cta-row dc-mt-lg">
              <q-btn
                flat
                no-caps
                class="dc-btn dc-btn--ghost"
                to="/pipelines"
                label="About pipelines"
                :icon-right="matArrowForward"
              />
            </div>
          </div>

          <pre class="dc-code dc-reveal" aria-label="Day-to-day commands">make node-poweroff                   <span class="dc-code__mute"># drain, then every lab machine, not the primary</span>
make node-wake
make node-resume

make node-add NAME=lab-host-e ADDR=192.0.2.15 SSH_USER=agent
make cluster-leave NODE=lab-host-b
make cluster-upgrade                 <span class="dc-code__mute"># newer k3s, one machine at a time</span>

make node-prepare                    <span class="dc-code__mute"># measuring tools, fan driver, governor</span>
make node-benchmark                  <span class="dc-code__mute"># how fast is each machine</span>
make cluster-usage                   <span class="dc-code__mute"># reserved next to really used</span>

make client-init PRIMARY=agent@192.0.2.10   <span class="dc-code__mute"># on another machine you work at</span>
make session-start NAME=first        <span class="dc-code__mute"># an agent that outlives your terminal</span>

make pipeline-plan NAME=pipeline-1   <span class="dc-code__mute"># divide a stack among the machines</span>
make pipeline-apply NAME=pipeline-1
make pipeline-run NAME=pipeline-1</pre>
        </div>
      </div>
    </section>

    <section class="dc-section dc-aurora">
      <div class="dc-shell text-center">
        <div class="dc-reveal dc-cta-block">
          <h2 class="dc-h2">Every step has a runbook</h2>
          <p class="dc-body dc-measure-tight dc-mx-auto dc-mt-md">
            The repository carries step-by-step procedures: what to run, what you should see, and
            what to do when you do not. They live under
            <span class="dc-inline-code">docs/runbooks/</span>.
          </p>
        </div>
      </div>
    </section>
  </q-page>
</template>

<script setup lang="ts">
import { matArrowForward } from '@quasar/extras/material-icons';
import { usePageMeta } from '@/composables/usePageMeta';
import { useReveal } from '@/composables/useReveal';

usePageMeta(
  '/get-started',
  'The commands that take a primary and a few lab machines to a k3s test cluster, register a project and run its first verification stage.',
  'Get started',
);
useReveal();

const needs = [
  {
    title: 'A primary',
    text: 'Linux on x86-64 with sudo, OpenSSH, curl, git, make, Python 3 and Docker for building images. One command tells you what is missing.',
  },
  {
    title: 'Lab machines',
    text: 'Linux on x86-64, a static address on the local network, an SSH server and a user with sudo. Nothing else has to be installed on them.',
  },
  {
    title: 'A project',
    text: 'A git repository whose verification can be run as commands in a fresh clone.',
  },
];
</script>
