import { useMeta } from 'quasar';
import { SITE_NAME, SITE_URL } from '@/config/site';

/**
 * Title, description and canonical address of one page. The title is the
 * page's own name followed by the site's; the home page passes none.
 */
export function usePageMeta(path: string, description: string, title?: string) {
  useMeta({
    title: title ? `${title} — ${SITE_NAME}` : `${SITE_NAME} — your lab as a test cluster`,
    meta: {
      description: { name: 'description', content: description },
      ogTitle: { property: 'og:title', content: title ?? SITE_NAME },
      ogDescription: { property: 'og:description', content: description },
    },
    link: {
      canonical: { rel: 'canonical', href: `${SITE_URL}${path === '/' ? '/' : path}` },
    },
  });
}
