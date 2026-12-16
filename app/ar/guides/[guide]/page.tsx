import { infoMetadata, PublicInfoRoute, type InfoRouteProps } from '@/components/public-info-route';

export const generateMetadata = ({ params }: InfoRouteProps) => infoMetadata('ar', params);

export default function InfoPage(props: InfoRouteProps) {
  return <PublicInfoRoute locale="ar" {...props} />;
}
