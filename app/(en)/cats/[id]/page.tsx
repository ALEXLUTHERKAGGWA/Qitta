import { catMetadata, PublicCatRoute, type CatRouteProps } from '@/components/public-cat-route';

export const generateMetadata = ({ params }: CatRouteProps) => catMetadata('en', params);

export default function CatPage(props: CatRouteProps) {
  return <PublicCatRoute locale="en" {...props} />;
}
