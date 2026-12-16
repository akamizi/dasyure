with Dasyure_HTTP_Response;
with Dasyure_HTTP_Request;

package Dasyure_HTTP_Compression is
   function Finalize
     (Request  : Dasyure_HTTP_Request.Data;
      Response : Dasyure_HTTP_Response.Data) return Dasyure_HTTP_Response.Data;
end Dasyure_HTTP_Compression;
