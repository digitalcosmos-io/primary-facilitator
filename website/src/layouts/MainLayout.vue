<template>
  <q-layout view="hHh lpR fff" class="cosmos-layout">
    <!-- Keyboard users land here first: one Tab past the browser chrome jumps
         the whole header instead of walking the nav on every page. -->
    <a class="skip-link" href="#main-content">Skip to content</a>

    <!-- Header: flat at rest, frosted glass once the page scrolls. -->
    <q-header class="dc-header" :class="{ 'dc-header--scrolled': scrolled }">
      <q-toolbar class="dc-toolbar">
        <router-link to="/" class="brand" :aria-label="SITE_NAME">
          <img class="brand__mark" src="/primary-facilitator-mark.svg" alt="" width="34" height="34" />
          <span class="brand__name">{{ SITE_NAME }}</span>
        </router-link>

        <q-space />

        <!-- Desktop navigation -->
        <nav class="nav gt-sm" aria-label="Main navigation">
          <q-btn
            v-for="item in NAV_ITEMS"
            :key="item.key"
            flat
            no-caps
            class="nav__link"
            :to="item.path"
            :exact="item.key === 'home'"
            :label="item.label"
          />
        </nav>

        <q-space class="gt-sm" />

        <div class="row items-center no-wrap q-gutter-sm">
          <q-btn
            flat
            round
            dense
            class="icon-btn"
            :icon="$q.dark.isActive ? matLightMode : matDarkMode"
            :aria-label="themeLabel"
            @click="toggleDarkMode(!$q.dark.isActive)"
          >
            <q-tooltip>{{ themeLabel }}</q-tooltip>
          </q-btn>

          <q-btn
            unelevated
            no-caps
            class="dc-btn dc-btn--primary cta-btn gt-sm"
            to="/get-started"
            label="Get started"
          />

          <q-btn
            flat
            round
            dense
            class="icon-btn lt-md"
            :icon="matMenu"
            :aria-label="drawerOpen ? 'Close menu' : 'Open menu'"
            :aria-expanded="drawerOpen"
            aria-haspopup="menu"
            @click="drawerOpen = !drawerOpen"
          />
        </div>
      </q-toolbar>
    </q-header>

    <!-- Mobile drawer -->
    <q-drawer v-model="drawerOpen" :dark="$q.dark.isActive" side="right" bordered class="dc-drawer">
      <q-scroll-area class="fit">
        <q-list padding>
          <q-item-label header class="text-weight-bold">{{ SITE_NAME }}</q-item-label>

          <q-item
            v-for="item in NAV_ITEMS"
            :key="item.key"
            clickable
            v-ripple
            :to="item.path"
            :exact="item.key === 'home'"
            @click="drawerOpen = false"
          >
            <q-item-section avatar>
              <q-icon :name="navIcons[item.key]" />
            </q-item-section>
            <q-item-section>{{ item.label }}</q-item-section>
          </q-item>
        </q-list>
      </q-scroll-area>
    </q-drawer>

    <q-page-container id="main-content">
      <router-view />
    </q-page-container>

    <!-- Footer -->
    <q-footer class="dc-footer">
      <div class="dc-shell footer__inner">
        <div class="footer__brand">
          <div class="brand brand--footer">
            <img class="brand__mark" src="/primary-facilitator-mark.svg" alt="" width="30" height="30" />
            <span class="brand__name">{{ SITE_NAME }}</span>
          </div>
          <p class="footer__tagline">{{ TAGLINE }}</p>
          <p class="footer__blurb">
            A package that turns lab machines into a k3s cluster and offers their resources to any
            project's own agentic workflow. It provides resources; the project orchestrates.
          </p>
        </div>

        <nav class="footer__col" aria-label="Footer navigation">
          <h2 class="footer__heading">Pages</h2>
          <ul class="footer__list">
            <li v-for="item in NAV_ITEMS" :key="item.key">
              <router-link :to="item.path">{{ item.label }}</router-link>
            </li>
          </ul>
        </nav>

        <div class="footer__col">
          <h2 class="footer__heading">Project</h2>
          <ul class="footer__list">
            <li>{{ LICENCE }}</li>
            <li>Runs on machines you own</li>
            <li>No account, no telemetry, no cookies</li>
          </ul>
        </div>
      </div>

      <div class="dc-shell footer__bar">
        <p>
          Built and maintained by
          <a :href="MAINTAINER_URL" rel="noopener">{{ MAINTAINER_NAME }}</a
          >.
        </p>
      </div>
    </q-footer>
  </q-layout>
</template>

<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue';
import { useQuasar } from 'quasar';
import {
  matLightMode,
  matDarkMode,
  matMenu,
  matHome,
  matHub,
  matAccountTree,
  matRocketLaunch,
  matFactCheck,
} from '@quasar/extras/material-icons';
import {
  LICENCE,
  MAINTAINER_NAME,
  MAINTAINER_URL,
  NAV_ITEMS,
  SITE_NAME,
  TAGLINE,
} from '@/config/site';

const $q = useQuasar();

// One icon per page key, for the mobile drawer.
const navIcons: Record<string, string> = {
  home: matHome,
  how: matHub,
  pipelines: matAccountTree,
  start: matRocketLaunch,
  status: matFactCheck,
};

const drawerOpen = ref(false);

const themeLabel = computed(() =>
  $q.dark.isActive ? 'Switch to the light theme' : 'Switch to the dark theme',
);

// Header goes from flat to frosted after a nudge of scrolling. Passive
// listener; state is purely cosmetic.
const scrolled = ref(false);
function onScroll() {
  scrolled.value = window.scrollY > 12;
}

// The visitor's explicit choice is a convenience kept in this browser only.
// Storage can be blocked, so every access is guarded and the page works without.
function savedTheme(): string | null {
  try {
    return localStorage.getItem('darkMode');
  } catch {
    return null;
  }
}

function toggleDarkMode(value: boolean): void {
  $q.dark.set(value);
  try {
    localStorage.setItem('darkMode', value ? 'true' : 'false');
  } catch {
    // storage unavailable — the choice lasts for this visit
  }
}

let systemTheme: MediaQueryList | null = null;
function onSystemTheme(e: MediaQueryListEvent) {
  // Follow the system until the visitor makes an explicit choice.
  if (savedTheme() === null) $q.dark.set(e.matches);
}

onMounted(() => {
  systemTheme = window.matchMedia('(prefers-color-scheme: dark)');
  systemTheme.addEventListener('change', onSystemTheme);
  const saved = savedTheme();
  $q.dark.set(saved !== null ? saved === 'true' : systemTheme.matches);

  onScroll();
  window.addEventListener('scroll', onScroll, { passive: true });
});

onBeforeUnmount(() => {
  window.removeEventListener('scroll', onScroll);
  systemTheme?.removeEventListener('change', onSystemTheme);
});
</script>

<style lang="scss">
// Unscoped: these style Quasar's own header/footer/drawer roots.
.cosmos-layout {
  .dc-header {
    // The header is fixed and QLayout pads the page container by its height, so
    // it never overlaps the hero — it takes the page background at rest and
    // frosts only once the visitor scrolls.
    background: var(--dc-bg);
    color: var(--dc-ink);
    box-shadow: none;
    border-bottom: 1px solid transparent;
    transition:
      background-color 0.35s var(--dc-ease),
      border-color 0.35s var(--dc-ease),
      backdrop-filter 0.35s var(--dc-ease);
  }

  .dc-header--scrolled {
    background: var(--dc-surface-glass);
    backdrop-filter: blur(18px) saturate(1.4);
    -webkit-backdrop-filter: blur(18px) saturate(1.4);
    border-bottom-color: var(--dc-line);
  }

  .dc-toolbar {
    width: 100%;
    max-width: var(--dc-shell);
    margin: 0 auto;
    min-height: 68px;
    padding-inline: clamp(16px, 5vw, 40px);
  }

  .brand {
    display: inline-flex;
    align-items: center;
    gap: 10px;
    text-decoration: none;
    color: inherit;
  }

  .brand__mark {
    display: block;
    height: auto;
    flex: none;
  }

  .brand__name {
    font-size: 1.05rem;
    font-weight: 700;
    letter-spacing: -0.01em;
  }

  .nav {
    display: flex;
    gap: 2px;
  }

  .nav__link {
    border-radius: 999px;
    padding: 6px 16px;
    font-weight: 500;
    color: var(--dc-ink-soft);

    &:hover {
      color: var(--dc-ink);
    }

    &.router-link-active {
      color: var(--dc-ink);
      background: var(--dc-accent-wash);
    }
  }

  .icon-btn {
    color: var(--dc-ink-soft);
  }

  .cta-btn {
    padding: 8px 20px;
    font-size: 0.9rem;
  }
}

.dc-drawer {
  background: var(--dc-bg) !important;
  color: var(--dc-ink);
}

// -----------------------------------------------------------------------------
// Footer
// -----------------------------------------------------------------------------

.dc-footer {
  background: var(--dc-bg-alt);
  color: var(--dc-ink);
  border-top: 1px solid var(--dc-line);

  .footer__inner {
    display: grid;
    gap: clamp(28px, 4vw, 56px);
    grid-template-columns: 1fr;
    padding-block: clamp(40px, 6vw, 72px);
  }

  @media (min-width: 768px) {
    .footer__inner {
      grid-template-columns: 1.6fr 1fr 1fr;
    }
  }

  .footer__tagline {
    margin: 16px 0 0;
    font-size: 1rem;
    color: var(--dc-ink);
  }

  .footer__blurb {
    margin: 10px 0 0;
    max-width: 46ch;
    font-size: 0.9rem;
    line-height: 1.65;
    color: var(--dc-ink-mute);
  }

  .footer__heading {
    margin: 0 0 14px;
    font-size: 0.76rem;
    font-weight: 700;
    letter-spacing: 0.14em;
    text-transform: uppercase;
    color: var(--dc-ink-mute);
  }

  .footer__list {
    list-style: none;
    margin: 0;
    padding: 0;
    display: grid;
    gap: 10px;
    font-size: 0.94rem;
    color: var(--dc-ink-soft);

    a {
      color: var(--dc-ink-soft);
      text-decoration: none;

      &:hover {
        color: var(--dc-accent);
      }
    }
  }

  .footer__bar {
    border-top: 1px solid var(--dc-line);
    padding-block: 20px;

    p {
      margin: 0;
      font-size: 0.84rem;
      color: var(--dc-ink-mute);
    }

    a {
      color: var(--dc-ink-soft);

      &:hover {
        color: var(--dc-accent);
      }
    }
  }
}
</style>
