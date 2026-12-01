import { onBeforeUnmount, onMounted } from 'vue';

/**
 * Scroll-reveal for elements carrying the `dc-reveal` class.
 *
 * Progressive enhancement by design: the hidden state in `app.scss` is scoped
 * behind the `dc-js` root class, which only this composable adds. Prerendered
 * HTML, crawlers and JS-disabled browsers therefore render fully visible
 * content — the animation is a bonus, never a prerequisite for reading the page.
 *
 * Honours `prefers-reduced-motion` (the CSS neutralises the transform, and we
 * skip the observer entirely) and re-scans on mount so a locale switch or a
 * soft navigation animates its new nodes.
 */
export function useReveal() {
  let observer: IntersectionObserver | null = null;

  onMounted(() => {
    if (typeof window === 'undefined' || !('IntersectionObserver' in window)) return;

    const root = document.documentElement;
    root.classList.add('dc-js');

    if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;

    observer = new IntersectionObserver(
      (entries) => {
        for (const entry of entries) {
          if (!entry.isIntersecting) continue;
          entry.target.classList.add('is-visible');
          observer?.unobserve(entry.target);
        }
      },
      { rootMargin: '0px 0px -8% 0px', threshold: 0.08 },
    );

    // Deferred a frame so the freshly mounted page has laid out.
    requestAnimationFrame(() => {
      document.querySelectorAll('.dc-reveal:not(.is-visible)').forEach((el) => {
        observer?.observe(el);
      });
    });
  });

  onBeforeUnmount(() => {
    observer?.disconnect();
    observer = null;
  });
}
