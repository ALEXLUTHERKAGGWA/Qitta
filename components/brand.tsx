'use client';

import { createElement, useEffect } from 'react';

export function QittaLogo({ label }: { label: string }) {
  useEffect(() => {
    // The supplied artwork remains visible during loading and on unsupported devices.
    void import('@/lib/qitta-logo')
      .then(({ registerQittaLogo }) => {
        registerQittaLogo();
      })
      .catch(() => {});
  }, []);

  return createElement(
    'qitta-logo',
    { className: 'brand-logo', role: 'img', 'aria-label': label, theme: 'light' },
    <svg
      className="brand-logo-fallback"
      viewBox="246 74 1557 752"
      width="176"
      height="85"
      aria-hidden="true"
    >
      <image href="/brand/qitta-logo.webp" width="2023" height="897" />
      <path d="M787 620q22 26 37 1t22-24" fill="none" stroke="#b97832" strokeWidth="3.6" />
      <circle cx="773" cy="607" r="28" fill="#c68635" />
      <path
        d="M752 590q25 9 41 35m-44-28q23 8 39 33m-42-25q19 7 34 28m-15-52q14 7 25 24m-15-26q15 8 24 22"
        stroke="#87511e"
        strokeWidth="3"
        fill="none"
      />
    </svg>,
  );
}

export function CatMark() {
  return (
    <svg viewBox="0 0 42 46" fill="none" aria-hidden="true">
      <path
        d="M8 28V7l12 8L34 7v21c0 18-26 18-26 0Z"
        stroke="currentColor"
        strokeWidth="1.8"
        strokeLinejoin="round"
      />
      <path
        d="M15 26h.1m12 0h.1m-8 6 2 2 2-2m-7 5c-2 4-7 5-9 2m18-2c2 4 7 5 9 2"
        stroke="currentColor"
        strokeWidth="2.4"
        strokeLinecap="round"
      />
      <path
        d="M10 30 2 28m8 6-8 2m30-6 8-2m-8 6 8 2"
        stroke="currentColor"
        strokeWidth="1.3"
        strokeLinecap="round"
      />
    </svg>
  );
}
