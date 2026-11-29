import {createSupabaseGateway} from './supabase.js';
import {createBusinessService} from './business.js?v=split-pending-20261116';

import {createNoticeCommand} from './order-notice-command.mjs';

export function createApi({clientProvider,noticePolicy=null}={}) {
  const gateway=createSupabaseGateway({clientProvider});
  return createBusinessService({gateway,noticeCommand:noticePolicy?createNoticeCommand({gateway,...noticePolicy}):null});
}
