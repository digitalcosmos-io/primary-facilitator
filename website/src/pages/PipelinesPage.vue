<template>
  <q-page>
    <section class="dc-aurora dc-page-head">
      <div class="dc-shell">
        <span class="dc-eyebrow">Pipelines</span>
        <h1 class="dc-display dc-page-head__title">A stack too large for one machine</h1>
        <p class="dc-lead dc-measure dc-mt-md">
          A job gets one machine and never more. When a project's test stack needs more processor
          and memory than any machine in the lab has, a pipeline divides it among them, service by
          service.
        </p>
      </div>
    </section>

    <section class="dc-section dc-section--alt">
      <div class="dc-shell">
        <div class="dc-split dc-split--wide-start">
          <div class="dc-reveal">
            <span class="dc-eyebrow">The division is a dialog</span>
            <h2 class="dc-h2">The tool cannot know your lab. Neither can the project.</h2>
            <p class="dc-body dc-mt-md">
              The project declares each service of its test stack and what it needs. The tool reads
              what each machine really offers and proposes a division: the largest service first,
              each onto the machine that keeps the most memory free afterwards, so no machine is
              filled to the point where it swaps.
            </p>
            <p class="dc-body dc-mt-md">
              Machines differ in more than size. Each one is measured: one core, all cores, disk
              writes. A service that says it prefers a fast core or a fast disk is tried first on
              the machine that measured best at it.
            </p>
            <p class="dc-body dc-mt-md">
              You move what you know better and accept. A move that does not fit is refused with
              the numbers. The accepted division is a small file you can read, edit and plan again.
            </p>
          </div>

          <div class="dc-reveal">
            <pre class="dc-code" aria-label="The division dialog"><span class="dc-code__mute">$</span> make pipeline-plan NAME=pipeline-1
NODE         CPU used/all  MEMORY used/all   SERVICES
lab-host-a      2.5/4.0     2.5/7.8 Gi     api cache
lab-host-b      3.0/8.0   10.0/15.6 Gi     database web
lab-host-c      0.0/2.0     0.0/3.9 Gi     -
left for test runners: 8.5 CPU, 14.8 Gi

a = accept   m &lt;service&gt; &lt;node&gt; = move   q = quit
<span class="dc-code__mute">&gt;</span> m web lab-host-c
refused: web needs 1 CPU and 6144 Mi;
         lab-host-c has 2 CPU and 4000 Mi left</pre>
            <p class="dc-small dc-mt-sm">Illustrative output with placeholder machine names.</p>
          </div>
        </div>
      </div>
    </section>

    <hr class="dc-seam" />

    <section class="dc-section">
      <div class="dc-shell">
        <header class="dc-reveal dc-section-head">
          <span class="dc-eyebrow">One commit through a pipeline</span>
          <h2 class="dc-h2">Images, the stack on its machines, the tests, one verdict</h2>
          <p class="dc-body dc-measure dc-mt-md">
            A pipeline tests one commit at a time, at the highest priority, so the change that is
            waiting to land gets the whole cluster. Other work carries on locally.
          </p>
        </header>

        <div class="dc-steps dc-mt-xl">
          <article v-for="step in steps" :key="step.title" class="dc-step dc-reveal">
            <h3 class="dc-h3">{{ step.title }}</h3>
            <p class="dc-small dc-mt-sm">{{ step.text }}</p>
          </article>
        </div>
      </div>
    </section>

    <section class="dc-section dc-section--alt">
      <div class="dc-shell">
        <div class="dc-split">
          <div class="dc-reveal">
            <span class="dc-eyebrow">Who decides what</span>
            <h2 class="dc-h2">The project says what. You say where.</h2>
            <div class="dc-table-wrap dc-mt-lg">
              <table class="dc-table">
                <thead>
                  <tr>
                    <th scope="col">Decision</th>
                    <th scope="col">Whose</th>
                  </tr>
                </thead>
                <tbody>
                  <tr v-for="row in decisions" :key="row.what">
                    <td>{{ row.what }}</td>
                    <td>{{ row.who }}</td>
                  </tr>
                </tbody>
              </table>
            </div>
          </div>

          <div class="dc-reveal">
            <span class="dc-eyebrow">In the project's profile</span>
            <pre class="dc-code dc-mt-sm" aria-label="Profile lines for a pipeline">pipeline_stack = deploy/test-stack

service.database.cpus = 2
service.database.memory = 4Gi
service.api.cpus = 2
service.api.memory = 2Gi
service.cache.cpus = 500m
service.cache.memory = 512Mi
service.cache.with = api

pipeline_build = make test-stack-images
pipeline_image.api = example-project/api
pipeline_stages = integration
stage.integration.shards = 4</pre>
            <p class="dc-small dc-mt-sm">
              The stack itself is shipped by the project as cluster manifests. The facilitator does
              not translate Compose files.
            </p>
          </div>
        </div>
      </div>
    </section>

    <section class="dc-section">
      <div class="dc-shell">
        <div class="dc-card dc-card--accent dc-reveal">
          <h2 class="dc-h3">Where this stands</h2>
          <p class="dc-body dc-mt-sm">
            A whole run has passed on a real lab with a small demonstration stack: two services on
            two machines, the tests as three shards on three machines, one verdict, stack removed.
            A stack built from a project's own images has not run yet. The claim, the queue,
            requests from operator machines and the closing of a pipeline's machines are written
            and tested against a simulated cluster, not yet run on a lab. A second pipeline needs
            machines of its own: a machine carries one pipeline.
          </p>
          <div class="dc-cta-row dc-mt-lg">
            <q-btn
              flat
              no-caps
              class="dc-btn dc-btn--ghost"
              to="/status"
              label="Full status"
              :icon-right="matArrowForward"
            />
          </div>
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
  '/pipelines',
  "A pipeline divides a project's test stack among unequal lab machines, service by service, in a dialog with the operator, and takes one commit through it at a time.",
  'Pipelines',
);
useReveal();

const steps = [
  {
    title: 'Take the pipeline',
    text: "One commit at a time, by a claim that says who asked, for which commit, since when and at which step. A request that names only the commit waits its turn for the first free pipeline, and two requests for one commit are one run. A project's workflow asks with one command, from the primary or from an operator machine. The run belongs to the primary and outlives the terminal that asked for it.",
  },
  {
    title: 'Close its machines',
    text: 'The run first checks that every machine of the division is up. For its length those machines take nothing but this run; work already there finishes, and other runs are sized as if the machines were full. Between runs they are ordinary lab machines.',
  },
  {
    title: 'Build the images',
    text: "The project's own command, in a clean checkout of the commit, told where to push and under which tag.",
  },
  {
    title: 'Start the stack',
    text: 'The manifests of that commit, each service on the machine of the division, with the size the plan counted with.',
  },
  {
    title: 'Run the tests',
    text: "Ordinary jobs, kept to the pipeline's own machines, on whatever the services left free. A stage cut into shards runs as several jobs side by side.",
  },
  {
    title: 'One verdict',
    text: 'The exit code of the stages. A stack that cannot be built or made ready is reported as that, never as a test failure.',
  },
  {
    title: 'Remove the stack',
    text: 'Whatever happened, including after an interrupt. Every commit gets a fresh one.',
  },
];

const decisions = [
  { what: 'Which services a test run needs, and their sizes', who: 'The project' },
  { what: 'What the tests are and how they are cut into shards', who: 'The project' },
  { what: 'Which service runs on which machine', who: 'You, per lab' },
  { what: 'Which machines a pipeline may use', who: 'You' },
  { what: 'Where there is room, and what does not fit', who: 'The facilitator' },
];
</script>
