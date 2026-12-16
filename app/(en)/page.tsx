import { homeMetadata, PublicHomeRoute, type HomeRouteProps } from '@/components/public-home-route';

export const generateMetadata = ({ searchParams }: HomeRouteProps) => homeMetadata('en', searchParams);

export default function Home(props: HomeRouteProps) {
  return <PublicHomeRoute locale="en" {...props} />;
}
