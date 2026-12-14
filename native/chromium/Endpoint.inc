class Endpoint final : public CefURLRequestClient {
public:
  Endpoint(int key, void (^reply)(int,NSData *)) : key_(key),reply_([reply copy]) {}
  void OnRequestComplete(CefRefPtr<CefURLRequest> req) override {
    auto response=req->GetResponse();
    int status=req->GetRequestStatus()==UR_SUCCESS && response ? response->GetStatus() : 0;
    if (!stopping) reply_(status,data_);
    endpoints.erase(key_);
    completeShutdown();
  }
  void OnUploadProgress(CefRefPtr<CefURLRequest>,int64_t,int64_t) override {}
  void OnDownloadProgress(CefRefPtr<CefURLRequest>,int64_t,int64_t) override {}
  void OnDownloadData(CefRefPtr<CefURLRequest> req,const void *bytes,size_t n) override {
    if (n > 1024*1024-data_.length) {req->Cancel(); return;}
    [data_ appendBytes:bytes length:n];
  }
  bool GetAuthCredentials(bool,const CefString&,int,const CefString&,const CefString&,CefRefPtr<CefAuthCallback>) override { return false; }
private:
  int key_;
  void (^reply_)(int,NSData *);
  NSMutableData *data_=[NSMutableData data];
  IMPLEMENT_REFCOUNTING(Endpoint);
};
