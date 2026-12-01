/**
 * Facts about the site that are not page copy. One place to change them; the
 * layout and the pages read from here.
 */

export const SITE_NAME = 'Primary Facilitator';
export const SITE_URL = 'https://primaryfacilitator.com';
export const TAGLINE = 'Your lab as one test cluster for agentic development.';

/** The maintainer, credited in the footer (and nowhere in the tool itself). */
export const MAINTAINER_NAME = 'Digital Cosmos';
export const MAINTAINER_URL = 'https://digitalcosmos.io';

export const LICENCE = 'Apache License 2.0';

export interface NavItem {
  key: string;
  label: string;
  path: string;
}

/** The pages, in menu order. Route names are the keys. */
export const NAV_ITEMS: NavItem[] = [
  { key: 'home', label: 'Overview', path: '/' },
  { key: 'how', label: 'How it works', path: '/how-it-works' },
  { key: 'pipelines', label: 'Pipelines', path: '/pipelines' },
  { key: 'start', label: 'Get started', path: '/get-started' },
  { key: 'status', label: 'Status', path: '/status' },
];
