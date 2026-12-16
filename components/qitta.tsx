'use client';
import type { ReactNode } from 'react';
import type { PublicCatalogue } from '@/lib/public-catalogue';
import { CheckCircle2, X } from 'lucide-react';
import { CatDetail } from './cat-detail';
import { Context, Modal } from './context';
import {
  AccountPanel,
  ApplyForm,
  AuthForm,
  ListingForm,
  PasswordRecoveryForm,
  PhoneForm,
  ProfileForm,
  RescuerForm,
} from './forms';
import { GuideModal, ReportModal } from './guides';
import { HomePage } from './home-page';
import { Footer, Header } from './site-layout';
import { useQittaState, type InitialListing } from './use-qitta';
import Workspace from './workspace';
export { CatCard } from './cat-browse';
export default function Qitta({
  routePath = '/',
  catalogue,
  offset = 0,
  initialListing,
  children,
}: {
  routePath?: string;
  catalogue?: PublicCatalogue | null;
  offset?: number;
  initialListing?: InitialListing;
  children?: ReactNode;
} = {}) {
  const value = useQittaState({ routePath, catalogue, offset, initialListing });
  const listing = initialListing?.cat;
  const currentListing = value.state.cats.find((item) => item.id === listing?.id) ?? listing;
  const { t, modal, state, session, cat, page, toast, setToast } = value;
  return (
    <Context.Provider value={value}>
      <div className="site">
        <Header />
        {page === 'workspace' ? (
          <Workspace />
        ) : currentListing ? (
          <CatDetail key={currentListing.id} cat={currentListing} standalone />
        ) : (
          (children ?? <HomePage />)
        )}
        <Footer />
        {modal === 'cat' && cat && (
          <CatDetail cat={state.cats.find((c) => c.id === cat.id) || cat} />
        )}{' '}
        {modal === 'recovery' && (
          <Modal title={t.recoveryTitle}>
            <PasswordRecoveryForm />
          </Modal>
        )}
        {modal === 'auth' && (
          <Modal title={t.welcome}>
            <AuthForm />
          </Modal>
        )}
        {modal === 'phone' && (
          <Modal title={t.phoneTitle}>
            {value.demo ? (
              <p className="info-note">{t.demoReadOnly}</p>
            ) : (
              <>
                <PhoneForm />
              </>
            )}
          </Modal>
        )}
        {modal === 'profile' && (
          <Modal wide title={t.profileTitle}>
            {value.demo ? (
              <p className="info-note">{t.demoReadOnly}</p>
            ) : (
              <>
                <ProfileForm />
              </>
            )}
          </Modal>
        )}
        {modal === 'apply' && cat && (
          <Modal title={t.questions}>
            {value.demo ? (
              <p className="info-note">{t.demoReadOnly}</p>
            ) : (
              <>
                <ApplyForm cat={cat} />
              </>
            )}
          </Modal>
        )}
        {modal === 'rescuer' && (
          <Modal wide title={t.rescuerSignupTitle}>
            {value.demo ? (
              <p className="info-note">{t.demoReadOnly}</p>
            ) : (
              <>
                <RescuerForm />
              </>
            )}
          </Modal>
        )}
        {modal === 'listing' && (
          <Modal wide title={t.listingTitle}>
            {value.demo ? (
              <p className="info-note">{t.demoReadOnly}</p>
            ) : (
              <>
                <ListingForm cat={cat && cat.rescuer_id === session?.id ? cat : undefined} />
              </>
            )}
          </Modal>
        )}
        {modal === 'account' && (
          <Modal title={t.account}>
            {value.demo ? (
              <p className="info-note">{t.demoReadOnly}</p>
            ) : (
              <>
                <AccountPanel />
              </>
            )}
          </Modal>
        )}
        {['privacy', 'proof', 'uae', 'promise'].includes(modal) && <GuideModal />}
        {modal === 'report' && <ReportModal />}
        {toast && (
          <div className="toast" role="status">
            <CheckCircle2 size={19} />
            {toast}
            <button aria-label={t.close} onClick={() => setToast('')}>
              <X size={16} />
            </button>
          </div>
        )}
      </div>
    </Context.Provider>
  );
}
