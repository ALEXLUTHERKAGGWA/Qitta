import { homeMetadata, PublicHomeRoute, type HomeRouteProps } from '@/components/public-home-route';

export const generateMetadata = ({ searchParams }: HomeRouteProps) =>
  homeMetadata('ar', searchParams);

export default function ArabicHome(props: HomeRouteProps) {
  return <PublicHomeRoute locale="ar" {...props} />;
}
