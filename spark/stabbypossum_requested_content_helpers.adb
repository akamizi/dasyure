package body Stabbypossum_Requested_Content_Helpers with SPARK_Mode is
   function Decide
     (Home_Requested : Boolean;
      Content_Valid : Boolean;
      Projection_Ready : Boolean) return Delivery_Action
   is
   begin
      if not Home_Requested then
         return Refresh_Only;
      elsif not Content_Valid then
         return Reject_Content;
      elsif not Projection_Ready then
         return Retry_Projection;
      else
         return Publish_Home;
      end if;
   end Decide;
end Stabbypossum_Requested_Content_Helpers;
