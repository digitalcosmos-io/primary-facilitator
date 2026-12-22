<template>
  <q-page>
    <section class="dc-aurora dc-page-head">
      <div class="dc-shell">
        <span class="dc-eyebrow">How it works</span>
        <h1 class="dc-display dc-page-head__title">One commit, one stage, one job</h1>
        <p class="dc-lead dc-measure dc-mt-md">
          The whole concurrency model is the cluster's own: each job says what it needs, the
          scheduler places it where it fits and queues the rest.
        </p>
      </div>
    </section>

    <section class="dc-section dc-section--alt">
      <div class="dc-shell">
        <header class="dc-reveal dc-section-head">
          <span class="dc-eyebrow">The parts</span>
          <h2 class="dc-h2">A primary, lab machines, and jobs between them</h2>
        </header>

        <div class="dc-steps dc-mt-xl">
          <article v-for="step in parts" :key="step.title" class="dc-step dc-reveal">
            <h3 class="dc-h3">{{ step.title }}</h3>
            <p class="dc-small dc-mt-sm">{{ step.text }}</p>
          </article>
        </div>
      </div>
    </section>

    <hr class="dc-seam" />

    <section class="dc-section">
      <div class="dc-shell">
        <div class="dc-split dc-split--wide-end">
          <div class="dc-reveal">
            <span class="dc-eyebrow">For a project</span>
            <h2 class="dc-h2">Discover it, or carry on without it</h2>
            <p class="dc-body dc-mt-md">
              A project finds an installation through one command on
              <span class="dc-inline-code">PATH</span> and describes its stages in a small manifest
              in its own tree. Nothing is vendored into the tool and nothing about the project is
              written into it.
            </p>
            <p class="dc-body dc-mt-md">
              On a machine with no facilitator, or when the answer is "not usable", the project runs
              locally exactly as before. Being optional is part of the contract.
            </p>
            <ul class="dc-list dc-mt-lg">
              <li v-for="rule in rules" :key="rule">{{ rule }}</li>
            </ul>
          </div>

          <div class="dc-reveal code-stack">
            <pre class="dc-code" aria-label="The commands a project's workflow uses"><span class="dc-code__mute"># in any worktree of your project</span>
primary-facilitator discover     <span class="dc-code__mute"># usable here?</span>
primary-facilitator capacity     <span class="dc-code__mute"># what is free</span>
primary-facilitator run unit     <span class="dc-code__mute"># this commit, on the cluster</span>
primary-facilitator logs RUN     <span class="dc-code__mute"># the full log, later</span></pre>
            <pre class="dc-code" aria-label="A project manifest"><span class="dc-code__mute"># .primary-facilitator/project.conf</span>
stage.unit.command = make test-unit
stage.unit.cpus = 2
stage.unit.memory = 4Gi

stage.integration.command = make test-integration
stage.integration.needs = unit
stage.integration.inner_docker = 1
stage.integration.size.small.cpus = 2
stage.integration.size.small.memory = 4Gi
stage.integration.size.large.cpus = 6
stage.integration.size.large.memory = 10Gi</pre>
          </div>
        </div>
      </div>
    </section>

    <section class="dc-section dc-section--alt">
      <div class="dc-shell">
        <header class="dc-reveal dc-section-head">
          <span class="dc-eyebrow">Verdicts</span>
          <h2 class="dc-h2">A failing test and a failing cluster are different answers</h2>
          <p class="dc-body dc-measure dc-mt-md">
            The exit code of a run is the stage's own. Codes 90 to 99 are reserved for the cluster,
            so a caller can always tell "the tests are red" from "this could not be judged here" and
            run locally instead.
          </p>
        </header>

        <div class="dc-table-wrap dc-mt-xl dc-reveal">
          <table class="dc-table">
            <thead>
              <tr>
                <th scope="col">Exit</th>
                <th scope="col">Meaning</th>
              </tr>
            </thead>
            <tbody>
              <tr v-for="row in exitCodes" :key="row.code">
                <td>
                  <span class="dc-inline-code">{{ row.code }}</span>
                </td>
                <td>{{ row.meaning }}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </section>

    <section class="dc-section">
      <div class="dc-shell">
        <header class="dc-reveal dc-section-head">
          <span class="dc-eyebrow">Safety</span>
          <h2 class="dc-h2">What it does to a machine, and what it never does</h2>
        </header>

        <div class="dc-bento dc-mt-xl">
          <article v-for="item in safety" :key="item.title" class="dc-card dc-reveal">
            <h3 class="dc-h3">{{ item.title }}</h3>
            <p class="dc-small">{{ item.text }}</p>
          </article>
        </div>
      </div>
    </section>
  </q-page>
</template>

<script setup lang="ts">
import { usePageMeta } from '@/composables/usePageMeta';
import { useReveal } from '@/composables/useReveal';

usePageMeta(
  '/how-it-works',
  'How Primary Facilitator runs a verification: a primary, lab machines, one job per stage of one commit, sizes chosen from free capacity, and verdicts that tell tests from infrastructure.',
  'How it works',
);
useReveal();

const parts = [
  {
    title: 'The primary',
    text: 'The machine you sit at. The agents work here, and it runs the control plane, the image registry and a read-only source of your repository. It keeps test jobs away from itself unless you let it take them, after the lab machines and with a reserve for the cluster.',
  },
  {
    title: 'The lab machines',
    text: 'Ordinary servers reached over SSH. Each joins as a node and keeps a reserve of processor and memory for whatever else runs on it.',
  },
  {
    title: 'A job',
    text: "One stage of one commit in its own pod: a fresh clone, the project's own command, a private Docker daemon when the stage starts containers. The pod is gone afterwards.",
  },
  {
    title: 'A size',
    text: 'Each stage declares the sizes it can run at. A run gets the largest that fits what is free and is told what it got, so the suite can pick its worker count. A stage that starts containers is also told what its own Docker daemon has, and may have a time limit of its own.',
  },
  {
    title: 'Waves and shards',
    text: 'Stages that do not need each other start together. A stage can be cut into shards: the same command as several jobs side by side, each told which part it is.',
  },
  {
    title: 'One verdict per commit',
    text: 'A stage that passed for a commit is not run again for it: the next request is answered from that run in a second and takes no machine. Another runner image or an edited stage runs again by itself, a red stage always does, and one flag insists on a new run.',
  },
  {
    title: 'An operator machine',
    text: 'Any machine you work at, macOS included, can be a client: one restricted SSH key to the primary. Its commit travels with the request, so nothing has to be on a code host first.',
  },
  {
    title: 'A stack to work against',
    text: "A project's stack can also be kept on the cluster for a person or an agent: start it, open its ports on localhost, run commands in it, read its logs. It ranks below every test run and is removed when left unused.",
  },
  {
    title: 'A primary that can move',
    text: 'The primary can be a dedicated machine nobody sits at. Its configuration is backed up and restored elsewhere, and the cluster is formed again around the new address.',
  },
  {
    title: 'A measured machine',
    text: 'Each machine is surveyed and benchmarked with standard Linux tools: one core, all cores, memory, disk. The results stay on the primary and steer where a service is placed. A stage that waits on one core or on disk can say so, and its job leans to the machine measured fastest at that.',
  },
  {
    title: 'A record of what runs cost',
    text: 'Every finished run leaves one line of text on the primary: what it reserved, where it ran, how long it waited and ran, and the processor time and peak memory it really used. One command prints the summary per stage and machine, so a person or an agent sizes a stage from measurements instead of guesses.',
  },
  {
    title: 'Fans and usage',
    text: 'Where the hardware allows it, the lowest fan speed is raised before work and put back after. One table shows what jobs reserved next to what each machine is really doing.',
  },
  {
    title: 'A priority',
    text: 'A run that lands a change goes ahead of a fix, and a fix ahead of new work. What does not fit waits in the queue instead of slowing the rest.',
  },
  {
    title: 'A queue that explains itself',
    text: 'A waiting run says what it waits behind, which machines it can never go to and why, and where and when it is expected. A run too big for every machine is refused instead of waiting for ever.',
  },
  {
    title: 'Maintenance without false failures',
    text: 'A machine is drained before it is rebooted, powered off or upgraded. A run evicted or lost with its machine is started once more.',
  },
];

const rules = [
  'The commit that runs on the cluster is the commit you are on; an uncommitted tree runs locally.',
  'A cluster failure falls back to a local run. A failing stage never does.',
  'Credentials are never built into an image; they arrive when a job starts.',
];

const exitCodes = [
  { code: '0', meaning: 'The stage passed.' },
  { code: '1 – 89', meaning: "The stage's own exit code: the tests judged the commit." },
  { code: '90', meaning: 'The commit could not be fetched.' },
  { code: '92', meaning: 'The stage needs a Docker daemon and none came up.' },
  { code: '93', meaning: 'The run ended without a verdict: evicted, past its deadline, removed.' },
  { code: '94', meaning: 'No usable facilitator here.' },
  { code: '95', meaning: 'The command was used wrongly.' },
  { code: '96', meaning: 'The run could not be prepared.' },
  { code: '130', meaning: 'The run was cancelled: recorded as that, never as a failing test.' },
];

const safety = [
  {
    title: 'Only what it created',
    text: 'Everything it writes on a machine or in the cluster is marked as its own. A k3s it did not install is never touched.',
  },
  {
    title: 'No credentials in the tree or in an image',
    text: 'Real settings live in one ignored local folder. Images are built without secrets.',
  },
  {
    title: 'Sudo only when asked',
    text: 'The rule that lets the tool act on a lab machine without a password is installed only on request, and removed with the machine.',
  },
  {
    title: 'A privileged daemon for containers',
    text: 'A stage that starts containers gets its own Docker daemon, which is privileged. Run only code you would run on that machine anyway.',
  },
  {
    title: 'A trusted network is assumed',
    text: 'The registry on the primary speaks plain HTTP without a password. That is acceptable on a lab network and nowhere else.',
  },
];
</script>

<style lang="scss" scoped>
.code-stack {
  display: grid;
  gap: 16px;
}
</style>
