/** Shared mark from the approved prototype; independent of media and theme. */
export function BrandMark() {
  return <svg className="brand-mark" viewBox="0 0 40 40" aria-hidden="true">
    <rect width="40" height="40" rx="12" fill="#2463eb" />
    <path d="M13 11h14v18H13z" fill="none" stroke="white" strokeWidth="2" />
    <path d="m18 16 7 4-7 4z" fill="white" stroke="none" />
  </svg>;
}
