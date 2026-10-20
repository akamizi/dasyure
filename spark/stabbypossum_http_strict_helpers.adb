package body Stabbypossum_HTTP_Strict_Helpers
  with SPARK_Mode
is
   function Has_Control_Char (S : String) return Boolean is
   begin
      for I in S'Range loop
         if Character'Pos (S (I)) < 32 or else Character'Pos (S (I)) = 127 then
            return True;
         end if;
         pragma Loop_Invariant
           (for all Seen in S'First .. I =>
              Character'Pos (S (Seen)) >= 32
              and then Character'Pos (S (Seen)) /= 127);
      end loop;
      return False;
   end Has_Control_Char;

   function Request_Accepted
     (Method_Allowed : Boolean;
      URI_Length     : Natural;
      Has_Host       : Boolean;
      Header_Count   : Natural;
      Header_Bytes   : Natural;
      Headers_Clean  : Boolean;
      Framing_Clean  : Boolean) return Boolean is
   begin
      return Method_Allowed
        and then URI_Length <= Max_URI_Length
        and then Has_Host
        and then Header_Count <= Max_Header_Count
        and then Header_Bytes <= Max_Header_Bytes
        and then Headers_Clean
        and then Framing_Clean;
   end Request_Accepted;

   function Classify
     (Method_Allowed       : Boolean;
      URI_Length            : Natural;
      Has_Host              : Boolean;
      Header_Count          : Natural;
      Header_Bytes          : Natural;
      Headers_Clean         : Boolean;
      Framing_Clean         : Boolean;
      Is_Websocket_Upgrade  : Boolean) return Http_Gate_Decision is
   begin
      if not Request_Accepted
        (Method_Allowed, URI_Length, Has_Host, Header_Count,
         Header_Bytes, Headers_Clean, Framing_Clean)
      then
         return Reject_Malformed;
      elsif Is_Websocket_Upgrade then
         return Reject_Websocket;
      else
         return Accept_Request;
      end if;
   end Classify;

end Stabbypossum_HTTP_Strict_Helpers;
