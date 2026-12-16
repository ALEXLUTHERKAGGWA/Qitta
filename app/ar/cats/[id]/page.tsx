import { catMetadata, PublicCatRoute, type CatRouteProps } from '@/components/public-cat-route';

export const generateMetadata = ({ params }: CatRouteProps) => catMetadata('ar', params);

export default function ArabicCatPage(props: CatRouteProps) {
  return <PublicCatRoute locale="ar" {...props} />;
}
