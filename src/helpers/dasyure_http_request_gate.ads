with Dasyure_HTTP_Fields;
with Dasyure_HTTP_Strict_Helpers;
package Dasyure_HTTP_Request_Gate is
   function Decide
     (Method, Target : String; Headers : Dasyure_HTTP_Fields.List)
      return Dasyure_HTTP_Strict_Helpers.Http_Gate_Decision;
end Dasyure_HTTP_Request_Gate;
