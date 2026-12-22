<template>
  <q-page>
    <section class="dc-aurora dc-page-head">
      <div class="dc-shell">
        <span class="dc-eyebrow">Status</span>
        <h1 class="dc-display dc-page-head__title">Early, and used on one real lab</h1>
        <p class="dc-lead dc-measure dc-mt-md">
          Each part is marked for what has actually happened to it: run for real on a lab, or
          written and tested but not yet run for real.
        </p>
      </div>
    </section>

    <section class="dc-section dc-section--alt">
      <div class="dc-shell">
        <div class="dc-table-wrap dc-reveal">
          <table class="dc-table">
            <thead>
              <tr>
                <th scope="col">Part</th>
                <th scope="col">State</th>
                <th scope="col">Notes</th>
              </tr>
            </thead>
            <tbody>
              <tr v-for="row in parts" :key="row.part">
                <td>{{ row.part }}</td>
                <td>
                  <span class="dc-state" :class="{ 'dc-state--proven': row.state === 'proven' }">{{
                    row.state
                  }}</span>
                </td>
                <td>{{ row.note }}</td>
              </tr>
            </tbody>
          </table>
        </div>
        <p class="dc-small dc-mt-md">
          Proven: run for real on a lab. Written: tested without a lab, or only in part. Planned:
          not built.
        </p>
      </div>
    </section>

    <hr class="dc-seam" />

    <section class="dc-section">
      <div class="dc-shell">
        <header class="dc-reveal dc-section-head">
          <span class="dc-eyebrow">Principles</span>
          <h2 class="dc-h2">What does not change as it grows</h2>
        </header>

        <div class="dc-bento dc-mt-xl">
          <article v-for="item in principles" :key="item.title" class="dc-card dc-reveal">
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
  '/status',
  'What of Primary Facilitator has run for real on a lab, what is written and tested, and what is planned.',
  'Status',
);
useReveal();

// Mirrors the Status section of the repository's README; change both together.
const parts = [
  {
    part: 'Preparing the primary, enrolling lab machines over SSH',
    state: 'proven',
    note: '',
  },
  {
    part: 'Forming the cluster, the image registry, priorities',
    state: 'proven',
    note: 'Taking a machine out is proven. Removing the whole cluster is written, not yet run for real.',
  },
  {
    part: 'Registering a project and checking it against the contract',
    state: 'proven',
    note: '',
  },
  {
    part: 'Verification stages as jobs, sized by free capacity',
    state: 'proven',
    note: 'For stages that need no project stack. A stage cut into shards spreads over machines under one run id.',
  },
  {
    part: 'A stage that passed for a commit is answered from that run, not run again',
    state: 'proven',
    note: 'A request while the same stage of the commit is still running follows that run; not yet run on a lab.',
  },
  {
    part: 'The command a project uses: discovery, capacity, runs',
    state: 'proven',
    note: "From a real project's directory and from operator machines. It says what a waiting run waits behind, and what a finished one used beside what it reserved.",
  },
  {
    part: 'A record per project of what runs reserved against what they used',
    state: 'proven',
    note: 'Text kept on the primary, read with one command, which also names a size that reserves far more than its runs used. A stage can lean to the machine measured fastest.',
  },
  {
    part: 'The kit a project copies, with its fall-back to local runs',
    state: 'proven',
    note: 'A first project runs its gates through it on the cluster, from the primary and from a second machine. One command keeps its copy current, another names what still runs locally.',
  },
  {
    part: 'Pipelines: a stack divided among machines',
    state: 'proven',
    note: "A whole run passed with a demonstration stack. A stack of a project's own images has not run yet.",
  },
  {
    part: 'A pipeline claimed while it is used, and a run owned by the primary',
    state: 'written',
    note: 'Status, wait, logs, cancel, a time limit, a queue of requests per project, requests from operator machines, and nodes that take nothing else for the length of a run. Tested against a cluster that is a script; not yet run on a lab.',
  },
  {
    part: 'A cache of public images on the primary',
    state: 'proven',
    note: "Every node and every job's own Docker daemon pull public images through it, so one is downloaded once for the whole lab.",
  },
  {
    part: 'Measuring machines: survey and benchmark, used when dividing a stack',
    state: 'proven',
    note: 'Network speed between machines is not measured yet.',
  },
  {
    part: 'Fan control around work, and a table of real usage',
    state: 'proven',
    note: 'Fans on Apple hardware only; raising them automatically around a run is written.',
  },
  {
    part: 'Operator machines as clients of the primary',
    state: 'proven',
    note: 'Run between two machines of a lab.',
  },
  {
    part: 'A limit on runs per client, sessions that outlive a terminal, a primary that can move',
    state: 'written',
    note: 'Tested over a real SSH connection to a disposable host.',
  },
  {
    part: 'A first project running its full verification on the cluster',
    state: 'proven',
    note: 'Its gates, a sharded suite and the suites that start their own containers run there, from two operator machines, several commits side by side. Its largest suite fits one machine at a time and is being cut into shards; its stack divided among machines does not run yet.',
  },
  {
    part: "A project's stack kept on the cluster to work against",
    state: 'proven',
    note: 'For sessions on the primary: up, open its ports, exec, logs, down; removed when unused. From client machines not yet.',
  },
  {
    part: "The repository's own procedures as workflow graphs",
    state: 'proven',
    note: 'Steps, what fans out, and what stops each loop. The graph gate refuses a loop without a stop.',
  },
];

const principles = [
  {
    title: 'Project-agnostic',
    text: 'Nothing about any project is written into the tool. What a project needs is said in its own profile.',
  },
  {
    title: 'Optional by contract',
    text: 'A project keeps working on a machine with no facilitator, and when one is not usable.',
  },
  {
    title: 'Local first',
    text: 'It runs on machines you own. No hosted service is in the path and no pipeline runs on a code host.',
  },
  {
    title: 'Says what was measured',
    text: 'Findings in the repository state what was run for real and what is still open.',
  },
];
</script>
