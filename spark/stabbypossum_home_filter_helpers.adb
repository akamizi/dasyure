package body Stabbypossum_Home_Filter_Helpers
  with SPARK_Mode
is
   function Shown (Filters : Home_Filters; Post : Post_Kind) return Boolean is
   begin
      if Filters.Exclude_Direct and then Post.Direct then
         return False;
      elsif Filters.Exclude_Reblogs and then Post.Reblog then
         return False;
      elsif Filters.Exclude_Quotes and then Post.Quote then
         return False;
      elsif Filters.Exclude_Replies and then Post.Reply_To_Another then
         return False;
      end if;
      return True;
   end Shown;
end Stabbypossum_Home_Filter_Helpers;
